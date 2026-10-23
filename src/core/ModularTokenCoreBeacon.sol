// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {ModularTokenCore} from "./ModularTokenCore.sol";
import {TokenProxy} from "../TokenProxy.sol";
import {ITokenBeacon} from "../ITokenBeacon.sol";
contract ModularTokenCoreBeacon is UpgradeableBeacon, ITokenBeacon{
    mapping(bytes32 => TokenProxy) proxies;
    constructor(address initialOwner) UpgradeableBeacon(address(new ModularTokenCore()), initialOwner){
    }
    function construct(address forwarder, bytes calldata config, uint256 flags) external returns (TokenProxy proxy){
        bytes32 salt = keccak256(abi.encodePacked(forwarder, config));
        if(address(proxies[salt]) != address(0))return proxies[salt];
        TokenProxy proxy = new TokenProxy{salt: salt}(address(this),forwarder,config);
        proxies[salt] = proxy;
        return proxy;
    }
}