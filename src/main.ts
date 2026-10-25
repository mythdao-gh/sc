/**
 * Token dashboard entry (master plan §6.6 T-7.2): mounts the m3-svelte app.
 * The imperative DOM wiring this file used to hold (2,279 lines — recoverable
 * in git history) moved into App.svelte; the business-logic modules
 * (./deploy, ./privacy, ./safe-owner, ./private-batch, ...) are unchanged.
 */
import { mount } from "svelte";
import App from "./App.svelte";

const root = document.querySelector<HTMLDivElement>("#app");
if (!root) throw new Error("The #app element is missing");

export default mount(App, { target: root });
