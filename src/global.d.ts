import type { EIP1193Provider } from "@mythdao/contract-api/host-railgun";

declare global {
  interface Window {
    ethereum?: EIP1193Provider;
  }
}

export {};
