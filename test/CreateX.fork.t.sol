// SPDX-License-Identifier: CC0-1.0 OR Unlicense OR WTFPL
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Token} from "../src/Token.sol";

interface ICreateX {
    function deployCreate2(bytes32 salt, bytes memory initCode) external payable returns (address);
}

/// @notice Fork regression test for the address math in script/Deploy.s.sol: CreateX guards
/// caller-supplied "random" salts as keccak256(salt) in deployCreate2, while its own
/// computeCreate2Address does not. Verified against the real CreateX on a mainnet fork.
contract CreateXForkTest is Test {
    address internal constant CREATEX = 0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed;
    bytes32 internal constant SALT = keccak256("token");
    // The deployer address used by deploy.sh, estimate-gas.sh, and the unit suite's
    // address-prediction anchor (tests/unit/deploy-address.test.mjs).
    address internal constant DEPLOYER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;

    function setUp() public {
        vm.createSelectFork("mainnet");
    }

    function create2Address(bytes32 salt, bytes memory initCode) internal pure returns (address) {
        bytes32 guardedSalt = keccak256(abi.encode(salt));
        return
            address(
                uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), CREATEX, guardedSalt, keccak256(initCode)))))
            );
    }

    function test_fork_create2AddressMatchesDeployCreate2() public {
        bytes memory initCode = abi.encodePacked(
            type(Token).creationCode, abi.encode(DEPLOYER, "Token", "TKN", 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2)
        );
        address predicted = create2Address(SALT, initCode);
        vm.assume(predicted.code.length == 0);

        address deployed = ICreateX(CREATEX).deployCreate2(SALT, initCode);

        assertEq(deployed, predicted);
        assertTrue(deployed.code.length > 0);
    }
}
