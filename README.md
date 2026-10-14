# Token contract + dashboard

This repository contains the `Token` smart contract and a small wallet-connected UI built with TypeScript, Vite, and vanilla HTML/CSS.

## Smart contract

The Foundry project contains the contract in [`src/Token.sol`](src/Token.sol). Use the existing Foundry commands to build and test it:

```sh
forge build
forge test
```

## Dashboard setup

Install the frontend dependencies:

```sh
npm install
```

Create a local environment file from [`.env.example`](.env.example):

```sh
cp .env.example .env
```

Set `VITE_TOKEN_ADDRESS` to the deployed `Token` address. Vite embeds `VITE_*` values at build time, so the address is intentionally not editable at runtime. The dashboard includes the four networks targeted by `script/Deploy.s.sol` (Ethereum, Optimism, Arbitrum, and Base) and uses the same deterministic address on each. Set `VITE_CHAIN_IDS` to narrow the list and `VITE_DEFAULT_CHAIN_ID` to choose the initial network. The optional per-network `VITE_RPC_URL_*` values override the built-in public RPCs for read-only access; the wallet can switch networks from the header selector.

Run the dashboard locally:

```sh
npm run dev
```

Create a production build with the configured address embedded:

```sh
npm run build
npm run preview
```

The UI supports injected EIP-1193 wallets and EIP-6963 multi-wallet discovery. It reads token metadata, balances, allowances, and cross-chain links, and provides forms for every public transaction on `Token`: ERC-20 transfers/approvals, deposits and withdrawals, cross-chain transfers, and the ERC-7786 `receiveMessage` gateway entrypoint. Owner-only controls (`addChain`, margin management, ownership transfer, and ownership renunciation) are rendered only after the connected account matches `owner()` on-chain; they are not shown to other accounts. `receiveMessage` is expected to revert for ordinary wallets that are not authorized gateways.

## Browser tests

Install the Playwright browser once, then run the end-to-end suite:

```sh
npx playwright install chromium
npm run test:e2e
```

The suite starts Anvil, deploys `Token`, serves the Vite app with the local address, injects two EIP-6963 test wallets, and verifies reads, owner gating, and a real token transfer.
