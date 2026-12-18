import { defineConfig, type Plugin } from "vitest/config";
import { spawn } from "node:child_process";

/**
 * Auto-start the sync5 bridge (bridge/bridge.mjs) with the dev server, so
 * the GUI's "sync5: connect" button works out of the box: the page always
 * opens its WebSocket against ws://<page host>:8790, and the bridge dials
 * whatever sync5d target the page passes (?host=&port= -- the GUI's host
 * field, e.g. the Next at 192.168.1.180).  If a bridge is already
 * running (started by hand), the spawned one dies on the port clash and
 * everything keeps working through the manual one.
 */
function sync5Bridge(): Plugin {
  return {
    name: "sync5-bridge",
    apply: "serve",
    configureServer(server) {
      // vitest runs the config through a dev server too -- never spawn
      // the bridge for test runs (the specs manage their own bridges)
      if (process.env.VITEST) return;
      const proc = spawn("node", ["bridge/bridge.mjs"], {
        stdio: "inherit",
      });
      proc.on("error", (e) => {
        server.config.logger.warn(`sync5 bridge spawn failed: ${e.message}`);
      });
      server.httpServer?.on("close", () => proc.kill());
      proc.on("exit", (code) => {
        if (code !== 0 && code !== null) {
          server.config.logger.warn(
            `sync5 bridge exited (code ${code}) -- if one is already running, that is fine; otherwise "sync5: connect" will be unreachable`,
          );
        }
      });
    },
  };
}

export default defineConfig({
  // The page is plain HTML/JS: no framework, no build-time imports beyond TS.
  // base './' keeps the asset URLs relative, so dist/ works from any
  // subpath -- a local file:// open AND GitHub Pages alike.
  base: "./",
  build: {
    target: "es2022",
    outDir: "dist",
  },
  plugins: [sync5Bridge()],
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
