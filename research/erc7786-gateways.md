# ERC-7786 gateway research: production + fork-test options

Research for wiring `Token` (OpenZeppelin `ERC20Crosschain` / `CrosschainLinked`) to production
ERC-7786 gateways on Ethereum (1), Optimism (10), Arbitrum (42161), and Base (8453).

## ERC-7786 itself

ERC-7786 ("Crosschain Messaging Gateway") defines a source-gateway interface
(`sendMessage(recipient, payload, attributes)` + `MessageSent` event) and a destination-side
`receiveMessage` call. It is co-authored by OpenZeppelin and Interop Labs (Axelar's initial
developer), and the Ethereum Foundation's Interoperability Working Group has endorsed it.
Sources: <https://www.erc7786.org/>,
<https://docs.openzeppelin.com/community-contracts/crosschain>

The token only needs an ERC-7786 **gateway adapter** contract address per chain to pass to
`addChain(gateway, chainId)`; all protocol specifics live behind the adapter.

## Gateway adapters available today

OpenZeppelin Community Contracts (`OpenZeppelin/openzeppelin-community-contracts`, MIT license,
v0.0.1, pragma `^0.8.27`) ships two production-ready adapters plus an "N out of M" composable
gateway:

| Adapter | Path (in that repo) | Underlying protocol | Destination delivery |
| --- | --- | --- | --- |
| `AxelarGatewayAdapter` | `contracts/crosschain/axelar/AxelarGatewayAdapter.sol` | Axelar General Message Passing (`callContract`) | Automated by Axelar relayers (gas via `AxelarGasService`) |
| `WormholeGatewayAdapter` | `contracts/crosschain/wormhole/WormholeGatewayAdapter.sol` | Wormhole Relayer (EVM chains only) | Wormhole automatic relayer; two-step send with native-fee `requestRelay` |
| `ERC7786OpenBridge` | `contracts/crosschain/ERC7786OpenBridge.sol` | Composes M adapters, executes when N delivered | "multi-sig" bridging |

Source: repo tree and README at
<https://github.com/OpenZeppelin/openzeppelin-community-contracts/tree/master/contracts/crosschain>.
The OpenZeppelin/Axelar OpenBridge announcement confirms that, at present, Axelar and Wormhole are
the protocols with ERC-7786 adapters:
<https://www.businesswire.com/news/home/20250613946310/en/OpenZeppelin-and-Axelar-Introduce-OpenBridge-Composable-Crosschain-Security-for-Onchain-Applications>

### Adapter details: Axelar

- Constructor: `(IAxelarGateway gateway, address initialOwner)` — the gateway is Axelar's
  canonical per-chain `AxelarGateway`, so the adapter is stateless w.r.t. the underlying network
  and can be deployed deterministically (CREATE2) with the same salt everywhere. The Axelar
  gateway address is the same on all OP-Stack L2s but differs on Ethereum (see table below), so
  a CREATE2 deployment yields one adapter address on mainnet and a second one shared by the L2s.
- `sendMessage` requires `msg.value == 0` and rejects attributes; it forwards through
  `gateway().callContract(axelarDestination, axelarTarget, adapterPayload)`. Axelar execution gas
  is paid separately at `AxelarGasService.payNativeGasForContractCall` (same address on every
  chain: `0x2d5d7d31F671F86C782533cc367F14109a082712`).
- Requires one-time owner configuration per chain:
  `registerChainEquivalence(erc7930ChainOnlyAddress, axelarChainIdString)` and
  `registerRemoteGateway(erc7930AddressOfRemoteAdapter)`.
- Dependencies: `@axelar-network/axelar-gmp-sdk-solidity` (the community repo pins tag v6.0.6 as a
  git submodule) and `@openzeppelin/contracts` v5.7+ (`draft-IERC7786`, `draft-InteroperableAddress`).

Sources:
<https://github.com/OpenZeppelin/openzeppelin-community-contracts/blob/master/contracts/crosschain/axelar/AxelarGatewayAdapter.sol>,
<https://docs.openzeppelin.com/community-contracts/crosschain>

### Axelar mainnet addresses and chain identifiers

From Axelar's official deployment registry
(`axelar-chains-config/info/mainnet.json` in
<https://github.com/axelarnetwork/axelar-contract-deployments>):

| Chain | chainId | axelarId | AxelarGateway | AxelarGasService |
| --- | --- | --- | --- | --- |
| Ethereum | 1 | `Ethereum` | `0x4F4495243837681061C4743b74B3eEdf548D56A5` | `0x2d5d7d31F671F86C782533cc367F14109a082712` |
| Optimism | 10 | `optimism` | `0xe432150cce91c13a887f7D836923d5597adD8E31` | same |
| Arbitrum | 42161 | `arbitrum` | `0xe432150cce91c13a887f7D836923d5597adD8E31` | same |
| Base | 8453 | `base` | `0xe432150cce91c13a887f7D836923d5597adD8E31` | same |

### Adapter details: Wormhole

- Constructor takes the chain's `IWormholeRelayer` and owner; uses Wormhole chain IDs rather than
  string names. Sending is two-step: `sendMessage` parks a `PendingMessage`, then `requestRelay`
  pays the Wormhole delivery fee in native gas (more moving parts than the Axelar adapter).
- Wormhole core bridge addresses and Automatic Relayer addresses per chain are listed in Wormhole's
  docs (<https://wormhole.com/docs/build/reference/contract-addresses/>), but the adapter's two-step
  flow and EVM-only scope make it a secondary option for this project.

## Other protocols (CCIP, LayerZero, Hyperlane, Across)

No ERC-7786 adapter source exists today for Chainlink CCIP, LayerZero v2, Hyperlane, or Across;
the OpenZeppelin/OpenBridge materials name Axelar and Wormhole as the adapter-enabled protocols
(same announcement above). A custom adapter is possible for any of them (each exposes
send/receive hooks), but that is new code, not configuration.

## CreateX address quirk (verified on mainnet fork)

CreateX (`0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed`) guards caller-supplied "random" salts in
`deployCreate2` as `keccak256(salt)` — see the final `else` of `_guard` in
<https://github.com/pcaversaccio/createx/blob/master/src/CreateX.sol> —
but its `computeCreate2Address` does **not** apply that guard, so it returns a different address
than `deployCreate2` actually deploys to. Verified empirically: `ContractCreation` event salt
`0x21c8160f…` equals `keccak256(keccak256("goatcoin"))`. `script/Deploy.s.sol` therefore computes
predicted addresses locally with the guarded-salt formula, and `test/CreateX.fork.t.sol` pins the
behavior as a fork regression test.

## Fork testing: what can and cannot be asserted

- `vm.createSelectFork("mainnet")` + deploy `AxelarGatewayAdapter` against the real Axelar gateway
  at `0x4F4495243837681061C4743b74B3eEdf548D56A5`, then call
  `Token.crosschainTransfer(InteroperableAddress.formatEvmV1(10, recipient), amount)`.
- Assert on the fork: (1) the token burns the bridged amount, (2) the real gateway emits
  `ContractCall(sender = adapter, destinationChain = "optimism", destinationContractAddress =
  checksummed remote adapter, payload = abi.encode(sender7930, recipient7930, tokenPayload))`.
  Implemented in `test/Token.axelar.fork.t.sol`.
- Cannot be asserted on a fork: Axelar consensus/validator approval and execution on the
  destination chain (that happens on Axelar's network and the destination chain itself), and gas
  underpayment behavior. Those need testnet/mainnet execution or Axelarscan monitoring.
- Note: Axelar's `callContract` is permissionless and only *emits* — on a fork it always "works",
  so the fork test validates wiring and payload encoding, not delivery. Delivery additionally
  requires `payNativeGasForContractCall` on the gas service; our adapter path doesn't pay gas,
  so transfers remain queued until gas is paid (see the adapter source: it does not call the gas
  service).

## Browser gas top-up (cross-chain swap deep links)

For "just enough for gas" native-token swaps into an L2, Relay documents a deep-link format that
pre-fills origin chain, recipient, and exact-output amount
(<https://docs.relay.link/references/api/api_guides/deep-linking>):

```text
https://relay.link/bridge/{chainName}?fromChainId={originChainId}&toAddress={recipient}&amount={amount}&tradeType=EXACT_OUTPUT
```

- `chainName` slugs used by deploy.sh: `ethereum`, `optimism`, `arbitrum`, `base`.
- `tradeType=EXACT_OUTPUT` makes `amount` the received (destination) amount — exactly what a gas
  top-up needs.
- Jumper (LI.FI) also supports `fromChain`/`toChain`/`fromToken`/`toToken` URL parameters and has
  a dedicated "Gas Top Up" flow (<https://docs.jumper.xyz/products/swap-bridge/overview>), but
  documents no recipient/exact-output parameter, so Relay is the better default for scripted
  deploys.

For automatic funding, the dashboard and `deploy.sh AUTO_TOP_UP=1` use Relay's `/quote/v2`
exact-output native bridge API. The browser path has the connected wallet sign the returned
transaction steps; the shell path requires an explicitly supplied deployer private key and
rejects signature (non-transaction) steps.

## Recommendation

Default to **Axelar via `AxelarGatewayAdapter`** for mainnet/Optimism/Arbitrum/Base:

1. It is the only ERC-7786 adapter with a one-call `sendMessage` (Wormhole needs a second
   fee-paying call) and the one OpenZeppelin and Axelar explicitly co-develop.
2. It is stateless and CREATE2-friendly, matching this repo's deterministic-deploy design; the
   same adapter bytecode+salt yields one address per Axelar-gateway family (mainnet vs L2s).
3. Fork testing against the real gateway verifies all wiring we control (selector, payload,
   destination name/address) — the only untestable part is Axelar's own delivery, which is
   Axelar's production service.
4. If stronger delivery assurance is wanted later, `ERC7786OpenBridge` can wrap the Axelar and
   Wormhole adapters as an N-of-M gateway without changing `Token`.

Follow-up known gap: message execution gas on Axelar is not prepaid by this flow; consider
calling `AxelarGasService.payNativeGasForContractCall` from the UI/deploy tooling (or accepting
queued messages) and revisiting once attributes are used to carry gas payment.
