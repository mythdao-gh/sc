// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {Token} from "../src/Token.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

interface ICreateX {
    struct Values {
        uint256 constructorAmount;
        uint256 initCallAmount;
    }
    function deployCreate2(
        bytes32 salt,
        bytes memory initCode
    ) external payable returns (address);
    function computeCreate2Address(
        bytes32 salt,
        bytes32 initCodeHash
    ) external view returns (address);
    function deployCreate2AndInit(
        bytes32 salt,
        bytes memory initCode,
        bytes memory data,
        Values memory values,
        address refundAddress
    ) external payable returns (address newContract);
}

contract DeployScript is Script {
    // CreateX is deployed at the same address on all chains
    ICreateX constant CREATEX =
        ICreateX(0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed);
    bytes32 constant SALT = keccak256("goatcoin");

    function setUp() public {}

    function run() public {
        address deployer = vm.envAddress("DEPLOYER");
        vm.startBroadcast(deployer);

        Token goatcoin = Token(
            CREATEX.deployCreate2(
                SALT,
                abi.encodePacked(
                    type(Token).creationCode,
                    abi.encode(deployer, "GoatCoin", "GOAT")
                )
            )
        );
        goatcoin.addMargin(IERC20(vm.envAddress("WETH_ADDR")), 3);
        goatcoin.addMargin(IERC20(vm.envAddress("USDC_ADDR")), 2);

        vm.stopBroadcast();
        console.log(address(goatcoin));
    }
}
