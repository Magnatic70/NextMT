# NextMT — the multitasking ZX Spectrum

**NextMT** is a custom ROM for the ZX Spectrum Next that runs **up to 12
BASIC programs at the same time** — each one a complete, private 48K
Spectrum you can switch between at the touch of a button.

It has been tested on a Kickstarter 3 version of the ZX Spectrum Next, but
should be able to run on a KS1 and KS2 too.

It is the original 1982 Sinclair 48K BASIC ROM, **patched in place** — not a
rewrite and not an emulator. The BASIC, the editor, the character set, the
error reports and the whole look-and-feel are untouched Sinclair code. The
patch adds a small preemptive kernel (a round-robin scheduler at 50 Hz)
in memory the original ROM never used, and gives six tape-era commands a
new job — because a Spectrum Next with an SD card no longer needs them.

**I built it using Vibe CLI from Mistral. It did the heavy lifting
assembly programming. All ideas and architecture of the kernel are mine.**

## What it can do

- Run up to **12 programs at once** on a standard 1 MB Spectrum Next
  (16 task slots; more memory allows more). Every task is an isolated
  48K machine: its own screen, variables and program.
- **Flip between their screens** with the DRIVE button while they all
  keep running. Switching the screen never switches execution.
- **Pass messages between tasks** while they run, over 16 channels.
- **Load, save and catalogue** BASIC programs (plus CODE, SCREEN$ and
  DATA variants) directly on the SD card — for yourself, or straight
  into a freshly created task.
- Do all of it from ordinary BASIC, with ordinary-looking commands.

## The commands

The new commands sit on the same keys as the words they replace — typed
exactly the way they always were:

| The key used to type | Now types | What it does now |
|---|---|---|
| `OPEN #` | `TASK_N` | Creates a new task and returns its id — with `"file"` it creates and loads |
| `CLOSE #` | `TASK_C` | Controls a task: end, pause, resume, show |
| `MOVE` | `SEND` | Posts a byte to other tasks over a channel |
| `VERIFY` | `RECV` | Receives a byte from a channel (used in expressions) |
| `FORMAT` | `REBOOT` | Restarts the whole machine |
| `LLIST` | `TASK_L` | Lists all tasks with their status |

`LOAD`, `SAVE`, `CAT` and `ERASE` keep their names and gained SD-card
power (`SAVE "1:MYPROG"` writes a `.TAP` file; `NEW` clears only the
calling task).

## A taste of it

```basic
10 REM a little clock in a second task
20 LET t = TASK_N
30 PRINT "child is task ";t
40 TASK_C t,4: REM look at it
50 TASK_C t,1: REM end it
```

```basic
10 REM parent waits for a byte, child sends one
20 LET c = TASK_N          REM spawn task c
30 LET d = RECV 0          REM wait for mail on channel 0
40 PRINT "task ";c;" says: ";d
50 REM inside the child: SEND 0,100,1  (value 100, for task 0)
```

## Getting started

Copy `out/NEXTMT_v1.nex` to the SD card of your Spectrum Next and start
it the usual way. The 1982 start-up screen appears with the banner
`© V100 NEXTMT MULTITASKING OS` — that © and the V-number are NextMT's
signature.

Read **`NextMT-manual.md`** (or the PDF next to it) for the full guide —
in the tradition of the classic Sinclair manuals: the task model, a
five-minute tour, every command with examples, and a technical corner
with the detailed error codes (`65280+code`, readable via `USR 1294`).

## Building it yourself

```bash
./build.sh m4        # assembles and structurally verifies out/nextmt_m4.nex
```

Requires [sjasmplus](https://github.com/z00m128/sjasmplus) and the
original 48K ROM image (`rom/48.rom`, byte-exact — the build checks its
MD5). The build verifies the NEX header, bank map, ROM byte-diff against
the original, and kernel/bootstrap signatures. `mttest` (`tests/src/`)
is the hardware test suite.

## Limitations

No directories or long file names yet (8.3 in the card root, `.TAP`
only); `MERGE` still reports `Nonsense in BASIC`; BREAK-key handling and
a few editor rough edges are on the roadmap.
