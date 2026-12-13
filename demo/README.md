# Mission Control — the NextMT IPC demo

A small satellite mission played out by four cooperating tasks. One
server, three stations — all talking over NextMT's IPC channels, all
visible by flipping screens with the **DRIVE** button.

## What it demonstrates

- **SEND with a task mask** — the simulator broadcasts one telemetry
  byte to several stations at once (mask = nav + telemetry tasks).
- **Blocking RECV** — every station parks at a `RECV` when it has
  nothing to do; it costs no CPU and wakes instantly on a byte.
- **Blocking SEND** — a `SEND` returns only when every addressed task
  has collected the byte, so the demo paces *itself*: the orbit speed
  is the speed of the slowest consumer. No `PAUSE`s anywhere.
- **Separate channels** — ch 3 carries orders (mission control →
  simulator), ch 1 carries telemetry (simulator → stations), ch 0
  carries status reports (simulator → mission control).
- **Live task states** — the server prints `TASK_L` every phase, so
  you see tasks flip between RUNNING and BLOCKED as the mission runs.

## The four programs

| File | Task | Role |
|---|---|---|
| `MCMAIN.TAP` | 0 (the one you load) | Server: spawns the stations, computes the masks, dispatches mission phases, prints the task list |
| `MCSIM.TAP` | child | Simulator: parks on ch 3 for a phase order, bursts the orbit angle (0-255) on ch 1, reports on ch 0 |
| `MCNAV.TAP` | child | Nav station: plots the satellite on a dotted orbit map |
| `MCNUM.TAP` | child | Telemetry: logs every angle/degrees received |

## Deploying on drive 1

The `.TAP` files are in `tests/tap/` (sources in `tests/src/`).
Upload them to the Next's external drive.

All four are saved with an auto-start line, so they run by themselves
the moment they load.

## Running it

On a freshly booted NextMT:

```basic
LOAD "1:MCMAIN"
```

That is all. MCMAIN auto-runs, spawns MCSIM, MCNAV and MCNUM, hands
out the masks, and the mission loops forever through its three phases
(orbit speeds 2/4/6 per tick). Flip through the screens with the
**DRIVE** button:

- the **nav** screen shows the satellite moving along its orbit,
- the **telemetry** screen logs the angle stream,
- the **sim** screen shows the current phase, tick and "PARKED -
  AWAITING ORDERS" whenever it is blocked,
- the **mission control** screen shows phase dispatches, the reported
  end angle and the live `TASK_L` task list.

Requirements: a fresh boot (the demo assumes task ids 1-3, so no other
tasks should be running) and the V10E ROM or later.
