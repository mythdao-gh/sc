import type { EIP1193Provider } from "@gkgo/contract-api/src/host-railgun.ts";

declare global {
  interface Window {
    ethereum?: EIP1193Provider;
  }
}

export {};
