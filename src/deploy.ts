import {
  concat,
  encodeAbiParameters,
  keccak256,
  stringToBytes,
  type Address,
  type Hex,
} from "viem";

/** CreateX is deployed at this address on all target networks. */
export const CREATEX_ADDRESS: Address = "0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed";

/** Must match script/Deploy.s.sol so browser and Forge deployments share the address. */
export const DEPLOY_SALT: Hex = keccak256(stringToBytes("goatcoin"));

export const DEFAULT_TOKEN_NAME = "GoatCoin";
export const DEFAULT_TOKEN_SYMBOL = "GOAT";

export function buildInitCode(creationBytecode: Hex, owner: Address, name: string, symbol: string): Hex {
  return concat([
    creationBytecode,
    encodeAbiParameters(
      [{ type: "address" }, { type: "string" }, { type: "string" }],
      [owner, name, symbol],
    ),
  ]);
}

/**
 * Predicts the CreateX deployCreate2 address. Verified against the deployed contract:
 * CreateX guards caller-supplied "random" salts as keccak256(salt) (its own
 * computeCreate2Address omits this guard — see test/CreateX.fork.t.sol).
 */
export function predictCreateXAddress(initCode: Hex, salt: Hex = DEPLOY_SALT): Address {
  const guardedSalt = keccak256(encodeAbiParameters([{ type: "bytes32" }], [salt]));
  const digest = keccak256(
    concat(["0xff", CREATEX_ADDRESS, guardedSalt, keccak256(initCode)]),
  );
  return `0x${digest.slice(-40)}` as Address;
}
