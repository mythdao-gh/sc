// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

/// @notice A minimal proxy for the CREATE3 deployment pattern: the proxy is deployed via
///         CreateX deployCreate3, so its address depends only on the salt — never on the
///         initcode — and stays stable across chains even when the implementation or its
///         per-chain configuration (name, symbol, WETH, authority data) differs.
///
///         The proxy starts inert: fallback reverts until the immutable bootstrapper
///         performs the one-time bootstrap(implementation, data), which records the
///         implementation and delegatecalls it with arbitrary bootstrap data (the
///         implementation's initializer). From then on every call delegates.
///
/// @dev All proxy state lives in namespaced slots (ERC-1967 implementation slot for
///      implementation, keccak-namespaced slot for the bootstrap flag) so the proxy never
///      collides with the implementation's storage layout. There is deliberately no
///      receive(): empty-calldata ETH sends route through the fallback and reach the
///      implementation's own receive/auto-deposit logic.
contract BootstrapProxy {
    error NotBootstrapper();
    error AlreadyBootstrapped();
    error InvalidImplementation();
    error NotBootstrapped();
    error BootstrapCallFailed(bytes returndata);

    /// @dev ERC-1967 implementation slot (keccak256("eip1967.proxy.implementation") - 1),
    ///      so explorers and tools recognize the proxy.
    bytes32 private constant _IMPLEMENTATION_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    /// @dev keccak256("token.bootstrap.done") - 1
    bytes32 private constant _BOOTSTRAPPED_SLOT = 0x5f9e4a6eb4cd917a4acb8de596179a28b93c8d212e04f1b7adde2a78b499a2cc;

    address public immutable bootstrapper;

    event Bootstrapped(address indexed implementation);

    constructor(address bootstrapper_) {
        bootstrapper = bootstrapper_;
    }

    function implementation() public view returns (address impl) {
        bytes32 slot = _IMPLEMENTATION_SLOT;
        assembly {
            impl := sload(slot)
        }
    }

    function bootstrapped() public view returns (bool done) {
        bytes32 slot = _BOOTSTRAPPED_SLOT;
        assembly {
            done := sload(slot)
        }
    }

    /// @notice One-time bootstrap: records the implementation and delegatecalls it with
    ///         `data` (typically the initializer and its abi-encoded config). Callable
    ///         only by the immutable bootstrapper, exactly once.
    function bootstrap(address implementation_, bytes calldata data) external {
        if (msg.sender != bootstrapper) revert NotBootstrapper();
        if (bootstrapped()) revert AlreadyBootstrapped();
        if (implementation_.code.length == 0) revert InvalidImplementation();
        bytes32 implSlot = _IMPLEMENTATION_SLOT;
        bytes32 doneSlot = _BOOTSTRAPPED_SLOT;
        assembly {
            sstore(doneSlot, 1)
            sstore(implSlot, implementation_)
        }
        emit Bootstrapped(implementation_);
        if (data.length > 0) {
            (bool ok, bytes memory returndata) = implementation_.delegatecall(data);
            if (!ok) revert BootstrapCallFailed(returndata);
        }
    }

    fallback() external payable {
        address impl = implementation();
        if (impl == address(0)) revert NotBootstrapped();
        assembly {
            calldatacopy(0, 0, calldatasize())
            let result := delegatecall(gas(), impl, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch result
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}
