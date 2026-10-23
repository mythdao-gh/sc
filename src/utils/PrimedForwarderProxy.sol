import {BeaconProxy} from "openzeppelin-contracts/contracts/proxy/beacon/BeaconProxy.sol";
contract RefujeProxy is BeaconProxy{
    constructor(address beacon, address deployer, address owner) BeaconProxy(beacon, abi.encodeWithSignature("initialize(address, address)",deployer, owner)){

    }
}