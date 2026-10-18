// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {IAuthorityModule, IAuthorityClaimable} from "../interfaces/IAuthorityModule.sol";
import {IFeeRelay} from "../interfaces/IFeeRelay.sol";

/// @notice Stake-based governance authority. Each core it serves gets a staking pool over
///         an arbitrary stake token (not necessarily the core's token), a designated
///         governor (the only authorized caller — itself typically a voting contract),
///         and stake-weighted fee payouts: the core's deposit fees accumulate here and are
///         distributed pro-rata to stakers.
///
///         Payout token flexibility comes from fee relay submodules: with no relay the
///         payout is the fee token directly (setups that use the fee token); a relay such
///         as UniswapFeeRelay converts fees into the stake token first (more complex
///         setups). The governor can swap the relay per core.
contract GovernanceAuthority is IAuthorityModule, IAuthorityClaimable {
    using SafeERC20 for IERC20;

    struct CoreConfig {
        IERC20 stakeToken;
        address governor;
        IERC20 payoutToken; // zero = pay fees in the fee (core) token directly
        IFeeRelay feeRelay; // zero = no conversion (direct payout)
    }

    event CoreClaimed(address indexed core, address stakeToken, address governor);
    event GovernorSet(address indexed core, address indexed previous, address indexed next);
    event FeeRouteSet(address indexed core, address payoutToken, address feeRelay);
    event Staked(address indexed core, address indexed account, uint256 amount);
    event Unstaked(address indexed core, address indexed account, uint256 amount);
    event FeesDistributed(address indexed core, uint256 amount);
    event RewardPaid(address indexed core, address indexed account, uint256 amount);

    error InvalidConfig();
    error NotClaimed(address core);
    error AlreadyClaimed(address core);
    error NotGovernor(address core, address caller);
    error AmountRequired();
    error InsufficientStake(uint256 requested, uint256 staked);
    error NothingToDistribute();

    uint256 private constant PRECISION = 1e18;

    mapping(address core => CoreConfig) public configOf;
    mapping(address core => mapping(address account => uint256)) public stakes;
    mapping(address core => uint256) public totalStaked;
    mapping(address core => uint256) public rewardPerTokenStored;
    mapping(address core => mapping(address account => uint256)) public userRewardPerTokenPaid;
    mapping(address core => mapping(address account => uint256)) public rewards;

    modifier updateReward(address core, address account) {
        if (account != address(0)) {
            rewards[core][account] = earned(core, account);
            userRewardPerTokenPaid[core][account] = rewardPerTokenStored[core];
        }
        _;
    }

    /// @dev First write wins, keyed by msg.sender (the core). Data:
    ///      abi.encode(stakeToken, governor, payoutToken, feeRelay).
    function claim(bytes calldata data) external {
        if (address(configOf[msg.sender].stakeToken) != address(0)) revert AlreadyClaimed(msg.sender);
        (IERC20 stakeToken, address governor, IERC20 payoutToken, IFeeRelay feeRelay) =
            abi.decode(data, (IERC20, address, IERC20, IFeeRelay));
        if (address(stakeToken) == address(0) || governor == address(0)) revert InvalidConfig();
        // A relay only makes sense when converting into a payout token.
        if (address(payoutToken) == address(0) && address(feeRelay) != address(0)) revert InvalidConfig();
        configOf[msg.sender] =
            CoreConfig({stakeToken: stakeToken, governor: governor, payoutToken: payoutToken, feeRelay: feeRelay});
        emit CoreClaimed(msg.sender, address(stakeToken), governor);
    }

    function isAuthorized(address core, address caller, bytes4, bytes calldata) external view returns (bool) {
        address governor = configOf[core].governor;
        if (governor == address(0)) revert NotClaimed(core);
        return caller == governor;
    }

    /// @dev Fees accumulate here; distribute() pays them out to stakers.
    function feeRecipient(address core) external view returns (address) {
        if (address(configOf[core].stakeToken) == address(0)) revert NotClaimed(core);
        return address(this);
    }

    function setGovernor(address core, address next) external {
        if (msg.sender != configOf[core].governor) revert NotGovernor(core, msg.sender);
        if (next == address(0)) revert InvalidConfig();
        emit GovernorSet(core, msg.sender, next);
        configOf[core].governor = next;
    }

    /// @notice Governor-only fee route change: swap the payout token and/or relay
    ///         submodule (e.g. from direct fee-token payouts to Uniswap-relayed stake
    ///         token payouts).
    function setFeeRoute(address core, IERC20 payoutToken, IFeeRelay feeRelay) external {
        if (msg.sender != configOf[core].governor) revert NotGovernor(core, msg.sender);
        if (address(payoutToken) == address(0) && address(feeRelay) != address(0)) revert InvalidConfig();
        configOf[core].payoutToken = payoutToken;
        configOf[core].feeRelay = feeRelay;
        emit FeeRouteSet(core, address(payoutToken), address(feeRelay));
    }

    function _payoutToken(address core) internal view returns (IERC20) {
        IERC20 configured = configOf[core].payoutToken;
        // Direct mode: fees are paid in the fee token — the core's own token.
        return address(configured) == address(0) ? IERC20(core) : configured;
    }

    function stake(address core, uint256 amount) external updateReward(core, msg.sender) {
        if (amount == 0) revert AmountRequired();
        stakes[core][msg.sender] += amount;
        totalStaked[core] += amount;
        configOf[core].stakeToken.safeTransferFrom(msg.sender, address(this), amount);
        emit Staked(core, msg.sender, amount);
    }

    function unstake(address core, uint256 amount) external updateReward(core, msg.sender) {
        uint256 staked = stakes[core][msg.sender];
        if (amount > staked) revert InsufficientStake(amount, staked);
        stakes[core][msg.sender] = staked - amount;
        totalStaked[core] -= amount;
        configOf[core].stakeToken.safeTransfer(msg.sender, amount);
        emit Unstaked(core, msg.sender, amount);
    }

    function earned(address core, address account) public view returns (uint256) {
        uint256 perToken = rewardPerTokenStored[core];
        return
            stakes[core][account] * (perToken - userRewardPerTokenPaid[core][account]) / PRECISION
                + rewards[core][account];
    }

    /// @notice Distribute the fees collected for `core` to its stakers, converting via
    ///         the configured relay when the payout token differs from the fee token.
    ///         Anyone may poke it; `minAmountOut` bounds relay slippage.
    function distribute(address core, uint256 minAmountOut) external {
        uint256 staked = totalStaked[core];
        if (staked == 0) revert NothingToDistribute();
        uint256 fees = IERC20(core).balanceOf(address(this));
        if (fees == 0) revert NothingToDistribute();
        CoreConfig memory cfg = configOf[core];
        uint256 rewardDelta;
        if (address(cfg.payoutToken) == address(0)) {
            rewardDelta = fees; // direct: fees stay in the core's token
        } else {
            IERC20(core).safeTransfer(address(cfg.feeRelay), fees);
            IERC20 payoutToken = cfg.payoutToken;
            uint256 before = payoutToken.balanceOf(address(this));
            uint256 paid = cfg.feeRelay.relay(IERC20(core), payoutToken, fees, minAmountOut);
            uint256 received = payoutToken.balanceOf(address(this)) - before;
            if (received != paid) revert InvalidConfig();
            rewardDelta = received;
        }
        rewardPerTokenStored[core] += rewardDelta * PRECISION / staked;
        emit FeesDistributed(core, rewardDelta);
    }

    /// @notice Claim accrued rewards. Stakes remain staked.
    function getReward(address core) external updateReward(core, msg.sender) {
        uint256 reward = rewards[core][msg.sender];
        if (reward == 0) return;
        rewards[core][msg.sender] = 0;
        _payoutToken(core).safeTransfer(msg.sender, reward);
        emit RewardPaid(core, msg.sender, reward);
    }
}
