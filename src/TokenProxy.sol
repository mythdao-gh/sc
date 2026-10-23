// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;
import {BeaconProxy} from "openzeppelin-contracts/contracts/proxy/beacon/BeaconProxy.sol";
contract TokenProxy is BeaconProxy{
    constructor(address beacon, address forwarder, bytes calldata config) BeaconProxy(beacon, abi.encodeWithSignature("initialize(address, bytes)",forwarder, config)){

    }
}