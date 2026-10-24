import { defineConfig } from "@playwright/test";

/**
 * Standalone probe config (mirrors the earlier panel probes): run one spec
 * against an already-running dev server passed via PANEL_URL. Kept separate
 * from playwright.config.ts so the full harness (forge + anvil + vite) is
 * not spawned for these probes.
 */
export default defineConfig({
  testDir: ".",
  testMatch: /refuje-railgun-probe\.spec\.ts|panels-render-probe\.spec\.ts/,
  timeout: 120_000,
  use: {
    headless: true,
  },
});
