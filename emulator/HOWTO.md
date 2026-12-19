# NextMT emulator -- build & run

A small virtual ZX Spectrum Next (Z80 + MMU subset + SD cards over SPI)
that boots the real NextMT `.nex` ROM -- in the browser (canvas + on-screen
keyboard) or in a terminal (text-only).  Written in TypeScript, no
native dependencies.

## What's in this package

| file | what it is |
|---|---|
| `NEXTMT_v10F.nex` | the current NextMT v1 ROM build -- ready to boot |
| `sdcard.img` | a 2 MiB FAT16 SD-card image with the test/demo programs: `E2LOAD`, `E2TWO`, `MTCHLD`, `MTIN`, `MTTEST` (the ROM test suite) and the mission-control IPC demo `MCMAIN`/`MCSIM`/`MCNAV`/`MCNUM` |
| `src/` | the VM core (`src/vm/`) and both front-ends |
| `bridge/` | optional sync5 companion (see below) |

## Prerequisites

- Node.js 22+ (23 recommended) and npm.  That's all; everything else
  comes with `npm install`.

## Browser GUI

```sh
npm install
npm run dev
```

Open <http://localhost:8787> (the dev server listens on all interfaces,
so it also works from another machine on your LAN).

First run: pick `NEXTMT_v10F.nex` as the ROM and `sdcard.img` as card 0.
The browser remembers both: reload the page and the whole session comes
back, including files the ROM saved to the card.  The "save .img"
button next to a card writes the (mutated) image back to a real file;
"revert" restores it to the bytes you picked.

Keyboard (the full table is in `README.md`):

- bare key = the K/L-mode matrix key; `Shift`/`Ctrl`+letter = Caps Shift
- `Alt`+key = Symbol Shift (E-mode tokens and symbols)
- `Esc` = E-mode entry (CS+SS together), then `Alt`+digit types the
  E-layer tokens (`Alt+4` = TASK_N, `Alt+9` = CAT, ...)
- `F2` = DRIVE button (task switch), `Shift`+`Space` or the BREAK button =
  BREAK (hold it like the real CAPS SHIFT + SPACE pair), `Backspace` =
  DELETE, arrow keys = the classic CS+5..8 cursors
- the on-screen keyboard always works when a browser shortcut steals
  your combo
- the mode buttons above the on-screen keyboard (ABC, K, SS, E, E+SS)
  relabel its keys with what each key types in that editor mode -- the
  labels are measured from the loaded ROM itself, so the custom
  keyword layer (TASK_N, RECV, K_INFO, ...) labels itself whatever
  build you run.  Display only: clicking a key still sends the raw key.

Buttons: Reset, DRIVE, BREAK, Screenshot (a PNG plus the raw 6912-byte `.SCR` the
hardware tooling uses), zoom 2x/3x/4x (3x is the default).

For a static build: `npm run build` (output in `dist/`), then serve it
with any static file server.

## Terminal UI

```sh
npm run tui -- NEXTMT_v10F.nex sdcard.img
```

The screen renders as the 24x32 character grid; anything that is not a
standard character (UDGs, graphics, pixel art) is left blank, and
colours are ignored -- text in, text out.

Keys (A+B means held together; terminals send no keyup, so every strike
is a short pulse):

- bare key = K/L-mode matrix key; `Shift`/`Ctrl`+letter = Caps Shift
- `Esc`+key = Symbol Shift; `Esc Esc` = E-mode entry, then `Esc`+digit
  for the E-layer tokens (`Esc+4` = TASK_N, `Esc+9` = CAT, ...)
- `F2` or `Esc+d` = DRIVE pulse
- `F3` or `Esc+Space` = screenshot: writes `nextmt-YYYYMMDD-HHMMSS.scr`
- `Ctrl+C` = quit

## sync5 (optional)

The existing `sync5cli.py` / `sync5d.py` tooling can read and write the
emulated cards: run `sync5d.py` on the ZX Next, start the emulator
(`npm run dev` also starts the bridge automatically; for a standalone
build run `node bridge/bridge.mjs`), type the Next's address into the
`sync5d:` field next to the connect button (default `192.168.1.180`,
remembered by the browser) and click "sync5: connect".  Drive mapping
is the same as on hardware: card 0 = `c:`, card 1 = `d:`.

## The ROM

`NEXTMT_v10F.nex` is the current official build (V10F: the v1 ROM with
the Z80/SD/load/save fixes).  Building a new ROM from
source is done in the main NextMT project (it needs an original 48K
ROM image, which is not distributable -- see that project's build
instructions).
