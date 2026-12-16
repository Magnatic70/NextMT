# bridge/ -- the sync5 companion bridge

A dumb byte pipe (~80 lines) with two ends (emu-plan.md R10):

- a WebSocket server the emulator page (or a headless test) connects
  to: one WS message = one write on the other side,
- a TCP client that dials into a running `sync5d.py`'s Next-facing
  port (default 2048).

From sync5d/sync5cli's point of view the emulator is just another Next
calling in with `.sync5 -listen`.  ALL sync5 protocol logic (framing,
the Poll/I loop, the verbs) lives in the page/headless core
(`../src/vm/sync5.ts`) -- this process carries bytes and nothing else.
The page OWNS the card images; sync5 file operations are executed by
the page's own JS, never here (one writer, no coordination bugs).

```sh
node bridge/bridge.mjs [--ws-port 8790] [--host 127.0.0.1] [--port 2048]
```

Run `sync5d.py` first (the dot dials in, so the service must be there),
then the bridge, then click "sync5: connect" in the page.  The
integration test (`../test/sync5-integration.spec.ts`) starts the same
bridge in-process against a test-private daemon.
