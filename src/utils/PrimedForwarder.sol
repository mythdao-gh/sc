// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {ECDSA} from "openzeppelin-contracts/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "openzeppelin-contracts/contracts/utils/cryptography/MessageHashUtils.sol";
import {Initializable} from "openzeppelin-contracts-upgradeable/contracts/proxy/utils/Initializable.sol";
import {OwnableUpgradeable} from "openzeppelin-contracts-upgradeable/contracts/proxy/access/OwnableUpgradeable.sol";

/// @notice A vanilla-CREATE2 primed forwarder. The proxy is deployed with constant
///         initcode (only its deployer is baked in), so its address is stable across
///         chains. It is then primed once with the chain-specific and user configuration
///         (WETH address, authority bootstrap data, brand — all opaque to the proxy),
///         which makes it CREATE the implementation contract with that state plus the
///         proxy's own address. The implementation address is CREATE(proxy, nonce 1),
///         so it is chain-stable too.
///
///         From then on the proxy forwards every call to the implementation with a
///         regular CALL (no delegatecall — no shared storage, no layout hazards),
///         appending the original sender ERC-2771-style so the implementation can
///         resolve the true caller, and moving funds across the boundary: ETH travels
///         with the forwarded call value, and ERC-20 deposits are pulled through the
///         proxy (pullFrom) so user allowances target the user-facing address.
contract PrimedForwarder is Initializable, OwnableUpgradeable{
    using SafeERC20 for IERC20;

    error NotDeployer();
    error AlreadyPrimed();
    error NotPrimed();
    error NotImplementation();
    error CreationFailed();
    error InvalidSignature();

    event Primed(address indexed implementation, bytes config);

    /// @dev Immutable state: the only account that may prime this proxy.
    address public immutable deployer;

    /// @dev The primed chain/user data (opaque here; the implementation decodes it).
    bytes public config;
    address public implementation;
    bool public primed;
    /// @dev True while prime() is running (the implementation's constructor executes).
    bool private _priming;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address deployer_, address owner)  external initializer{
        __Ownable_init(owner);
        deployer = deployer_;
    }

    function upgrade(address newStoreImplementation, bytes calldata data) external onlyOwner{
        ERC1967Utils.upgradeToAndCall(newStoreImplementation, data);
    }

    function deprime(address deployer_) onlyOwner{
        deployer = deployer_;
        primed = false;
    }

    /// @notice One-time priming: stores the configuration and CREATEs the implementation
    ///         with initcode = creationCode ++ abi.encode(proxy, config). Callable only
    ///         by the immutable deployer, exactly once.
    function prime(bytes memory creationCode, bytes memory config_) external returns (address impl) {
        if (msg.sender != deployer) revert NotDeployer();
        return _prime(creationCode, config_);
    }

    /// @notice Signature-gated priming for private deployments: the deployer authorizes
    ///         the exact (proxy, code, config) tuple with an EIP-191 signature, so a
    ///         relayer (e.g. RAILGUN's Relay Adapt) can prime without being the deployer
    ///         — the deployer key never funds or submits a transaction. The payload binds
    ///         the proxy address (no cross-proxy replay) but not the chain (the proxy
    ///         address is chain-stable, so one signature authorizes every chain).
    function prime(bytes memory creationCode, bytes memory config_, bytes memory signature)
        external
        returns (address impl)
    {
        bytes32 payloadHash = keccak256(abi.encode(address(this), keccak256(creationCode), keccak256(config_)));
        address recovered = ECDSA.recover(MessageHashUtils.toEthSignedMessageHash(payloadHash), signature);
        if (recovered != deployer) revert InvalidSignature();
        return _prime(creationCode, config_);
    }

    function _prime(bytes memory creationCode, bytes memory config_) private returns (address impl) {
        if (primed) revert AlreadyPrimed();
        primed = true;
        config = config_;
        bytes memory initCode = abi.encodePacked(creationCode, abi.encode(address(this), config_));
        _priming = true;
        assembly {
            impl := create(0, add(initCode, 0x20), mload(initCode))
        }
        _priming = false;
        if (impl == address(0)) revert CreationFailed();
        implementation = impl;
        emit Primed(impl, config_);
    }

    /// @notice Lets the implementation place a call FROM the proxy's address — used so
    ///         authority claims (keyed by msg.sender) register the user-facing proxy
    ///         address rather than the implementation. Only during priming (the
    ///         implementation's constructor) or from the implementation itself.
    function forwardCall(address target, bytes calldata data) external {
        if (!_priming && msg.sender != implementation) revert NotImplementation();
        (bool ok, bytes memory returndata) = target.call(data);
        if (!ok) {
            assembly {
                revert(add(returndata, 0x20), mload(returndata))
            }
        }
    }

    /// @notice Funds-across hook: the implementation pulls user deposits through the
    ///         proxy, so allowances target the user-facing proxy address. Only the
    ///         implementation may call it.
    function pullFrom(IERC20 token, address from, uint256 amount) external {
        if (msg.sender != implementation) revert NotImplementation();
        token.safeTransferFrom(from, address(this), amount);
        token.safeTransfer(implementation, amount);
    }

    /// @dev Forward everything (including plain ETH sends) to the implementation with a
    ///      regular CALL, appending the original sender for ERC-2771-style resolution.
    fallback() external payable {
        address impl = implementation;
        if (impl == address(0)) revert NotPrimed();
        assembly {
            let size := calldatasize()
            calldatacopy(0, 0, size)
            mstore(size, shl(96, caller()))
            let success := call(gas(), impl, callvalue(), 0, add(size, 20), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch success
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}
