import { defineConfig } from "vitest/config";

export default defineConfig({
  // The page is plain HTML/JS: no framework, no build-time imports beyond TS.
  // base './' keeps the asset URLs relative, so dist/ works from any
  // subpath -- a local file:// open AND GitHub Pages alike.
  base: "./",
  build: {
    target: "es2022",
    outDir: "dist",
  },
  server: {
    port: 8787,
    // listen on all interfaces, not just localhost, so the page is
    // reachable from other machines on the LAN (npm run dev then
    // prints the LAN URLs; a firewall may still need port 8787 open)
    host: true,
  },
  test: {
    environment: "node",
    include: ["test/**/*.spec.ts"],
  },
});
