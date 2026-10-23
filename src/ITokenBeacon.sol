import {TokenProxy} from "./TokenProxy.sol";
interface ITokenBeacon{
    function construct(address forwarder, bytes calldata config, uint256 flags) external returns (TokenProxy proxy)
}