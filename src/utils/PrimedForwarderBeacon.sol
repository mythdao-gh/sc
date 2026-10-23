// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {PrimedForwarder} from "./PrimedForwarder.sol";
import {PrimedForwarderProxy} from "./PrimedForwarderProxy.sol";
contract PrimedForwarderBeacon is UpgradeableBeacon{
    mapping(bytes32 => PrimedForwarderProxy) proxies;
    constructor(address initialOwner) UpgradeableBeacon(address(new PrimedForwarder()), initialOwner){
    }
    function construct(address deployer, address owner, uint256 flags) external returns (PrimedForwarderProxy proxy){
        bytes32 salt = keccak256(abi.encodePacked(deployer, owner));
        if(address(proxies[salt]) != address(0))return proxies[salt];
        PrimedForwarderProxy proxy = new PrimedForwarderProxy{salt: salt}(address(this)deployer, owner);
        proxies[salt] = proxy;
        return proxy;
    }
}