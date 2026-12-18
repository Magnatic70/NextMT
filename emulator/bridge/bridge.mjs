#!/usr/bin/env node
/**
 * bridge.mjs -- the sync5 companion bridge (E3).
 *
 * A dumb byte pipe with two ends:
 *   - a WebSocket server the emulator page (or a headless test) connects
 *     to; every WS message is one send on the other side,
 *   - a TCP client that dials into a running sync5d.py's Next-facing port
 *     (default 2048), so from sync5d's point of view the emulator is just
 *     another Next calling in with `.sync5 -listen`.
 *
 * ALL sync5 protocol logic (framing, the Poll/I loop, the verbs) lives in
 * the page/headless core (src/vm/sync5.ts); this process carries bytes and
 * nothing else (emu-plan.md R10, the one-writer rule: file operations are
 * executed by the page's own JS against its card images).
 *
 * The PAGE chooses the sync5d target per connection via the WS query
 * string (?host=192.168.1.180&port=2048 -- the GUI's host field), so one
 * bridge serves any Next on the LAN; the CLI defaults below are the
 * fallback for a bare `node bridge/bridge.mjs`.
 *
 * Usage:  node bridge/bridge.mjs [--ws-port 8790] [--host 127.0.0.1] [--port 2048]
 */

import net from "node:net";
import { WebSocketServer } from "ws";

function arg(name, dflt) {
  const i = process.argv.indexOf(`--${name}`);
  return i > 0 && process.argv[i + 1] ? Number(process.argv[i + 1]) : dflt;
}

const WS_PORT = arg("ws-port", 8790);
const HOST = process.argv.includes("--host")
  ? process.argv[process.argv.indexOf("--host") + 1]
  : "127.0.0.1";
const PORT = arg("port", 2048);

export function startBridge({ wsPort = WS_PORT, host = HOST, port = PORT } = {}) {
  const wss = new WebSocketServer({ port: wsPort });
  const sockets = new Set();
  wss.on("connection", (ws, req) => {
    // per-connection target from the page (?host=&port=), CLI default as
    // the fallback -- one bridge can talk to any Next on the LAN
    const url = new URL(req?.url ?? "/", "http://localhost");
    const targetHost = url.searchParams.get("host") || host;
    const targetPort = Number(url.searchParams.get("port")) || port;
    const sock = net.connect({ host: targetHost, port: targetPort }, () => {
      console.error(`bridge: page connected -> ${targetHost}:${targetPort}`);
    });
    sock.setNoDelay(true); // raw words must never coalesce with frames
    sockets.add(sock);
    ws.on("message", (data) => {
      if (!sock.destroyed) sock.write(data);
    });
    ws.on("close", () => sock.destroy());
    ws.on("error", () => sock.destroy());
    sock.on("data", (d) => {
      if (ws.readyState === ws.OPEN) ws.send(d);
    });
    sock.on("close", () => {
      sockets.delete(sock);
      try { ws.close(1000, `sync5d ${targetHost}:${targetPort} closed the link`); } catch { /* already gone */ }
      console.error("bridge: sync5d side closed");
    });
    sock.on("error", (e) => {
      console.error(`bridge: sync5d error: ${e.message}`);
      // close reason carries the target to the page so the GUI can say
      // WHY the click failed ("no route to 192.168.1.180:2048")
      try { ws.close(1011, `no route to ${targetHost}:${targetPort}`); } catch { /* already gone */ }
    });
  });
  const close = () => {
    for (const s of sockets) s.destroy();
    wss.close();
  };
  wss.on("listening", () => {
    console.error(`bridge: WebSocket on ws://0.0.0.0:${wsPort} (default target ${host}:${port})`);
  });
  return { close, wsPort };
}

// run as a script; import as a module (the tests) without starting
if (process.argv[1] && process.argv[1].endsWith("bridge.mjs")) {
  startBridge();
  process.on("SIGINT", () => process.exit(0));
}
