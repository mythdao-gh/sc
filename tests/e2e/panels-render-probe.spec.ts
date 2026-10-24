import { expect, test } from "@playwright/test";

/**
 * Render probes for the Svelte deploy panels (T-3.3/T-4.4): each panel must
 * mount with its execution-mode control. Run from sc with the panel dev
 * servers up:
 *   PANEL_URL / SPHINC_PANEL_URL / AUTOLIFT_PANEL_URL env vars.
 */
test("sphinc panel renders with the execution-mode control", async ({ page }) => {
  const url = process.env.SPHINC_PANEL_URL;
  if (!url) throw new Error("SPHINC_PANEL_URL is required");
  await page.goto(url);
  await expect(page.locator("h2", { hasText: "Deploy the wallet provider" })).toBeVisible();
  await expect(page.locator("#execution-mode")).toBeVisible();
  await expect(page.locator("#execution-mode option[value=wallet]")).toBeAttached();
});

test("autolift panel renders with the execution-mode control", async ({ page }) => {
  const url = process.env.AUTOLIFT_PANEL_URL;
  if (!url) throw new Error("AUTOLIFT_PANEL_URL is required");
  await page.goto(url);
  await expect(page.locator("h2", { hasText: "Deploy the Store" })).toBeVisible();
  await expect(page.locator("#execution-mode")).toBeVisible();
  await expect(page.locator("#execution-mode option[value=wallet]")).toBeAttached();
});
