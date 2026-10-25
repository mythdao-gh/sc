import { fileURLToPath } from "node:url";
import { resolve } from "node:path";
import { defineConfig } from "vite";
import { svelte } from "@sveltejs/vite-plugin-svelte";

// m3-svelte's styles.css exports use a `style` condition Vite does not match on
// bare specifiers — alias the package files directly (wallitify's pattern).
const m3Etc = resolve(
  fileURLToPath(new URL(".", import.meta.url)),
  "node_modules/m3-svelte/package/etc",
);

export default defineConfig({
  server: {
    port: 5173,
  },
  plugins: [svelte()],
  resolve: {
    alias: {
      "m3-svelte-styles": resolve(m3Etc, "styles.css"),
      "m3-svelte-recommended-styles": resolve(m3Etc, "recommended-styles.css"),
    },
  },
});
