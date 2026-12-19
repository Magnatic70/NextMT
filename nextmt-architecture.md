# NextMT — architecture and dynamics

This document describes how NextMT works on the inside: the memory
model, the task model, the scheduler, the syscall interface, the
keyword layer, IPC, storage, and how the pieces move at run time.
Addresses and offsets are those of the current ROM (V1xx, m4 build);
they are stable in shape but individual constants shift as the ROM
grows. The authoritative sources are `src/nextmt_m4.asm` (heavily
commented, the real spec) and `handover/nextmt-handover.md` (the
engineering log).

---

## 1. What NextMT is

NextMT is the original Sinclair 48K ROM with a multitasking kernel
grafted into it. A stock .NEX boots on a ZX Spectrum Next, the machine
runs at the 28 MHz hand-over speed, and instead of one Spectrum you
get up to 12 independent ones — each with its own memory, its own
BASIC program, its own screen, and its own error state. Tasks are
switched by the kernel on a 50 Hz frame tick (preemptive round-robin),
can block each other and wake each other through 16 byte-wide IPC
channels, and share two SD cards through FAT16/FAT32 drivers for
LOAD/SAVE/CAT/ERASE.

The design rule throughout: **the stock ROM stays stock wherever it
can.** The interpreter, editor, tokenizer, expression scanner, syntax
tables and tape-name machinery all run unmodified; the kernel owns
only the interrupt, the memory map, and a set of small trampolines at
the seams. Every patched byte range is documented and enforced by the
build (`build.sh rrange` fails the build on any byte outside the
approved ranges).

## 2. Memory architecture

### 2.1 The ZX Next MMU

The Next's 8 KiB MMU slots are the foundation of the whole design:

| Slot | Address range | Who owns it at run time |
|---|---|---|
| 0 | $0000-$1FFF | ROM lower half (page 12) — never remapped |
| 1 | $2000-$3FFF | ROM upper half (page 13) normally; **page 16 (kernel)** during a tick or syscall |
| 2 | $4000-$5FFF | the current task's *plate* (screen bitmap + sysvars + program + workspace); page 10 when the task is visible |
| 3–7 | $6000-$FFFF | the rest of the current task's 48K image |
| 7* | $E000-$FFFF | page 17 (the storage module) while a load/save/CAT runs |

The critical observation: on a 48K Spectrum the screen bitmap
($4000-$5AFF), the system variables ($5C00-$5CFF), the BASIC program
area and the workspace all live in the same 8 KiB slot — slot 2. NextMT
calls this 8 KiB block the **plate**. A task *is* its plate plus its
slots 3–7: six private 8 KiB pages per task that together form a
complete, unmodified 48K memory image.

### 2.2 Fixed pages

| Page | Contents |
|---|---|
| 10 | the display plate — the page the ULA renders; the visible task's slot 2 |
| 12 / 13 | the patched ROM halves (lower / upper) |
| 16 | the kernel: code, TCBs, buffers (viewed at $2000 while mapped) |
| 17 | the storage module: SD/FAT/TAP engine (mapped in slot 7 during module runs) |

Each task's six pages are allocated from the expansion-RAM pool at
task birth; the page numbers live in the task's TCB, so the kernel can
remap any task's whole memory image into the machine in six NEXTREG
writes.

### 2.3 The display model

The ULA always renders page 10. When the visible task switches, the
kernel copies the 8 KiB plate *out* of page 10 into the outgoing
task's private plate page and the incoming task's plate *into* page 10
(two 8 KiB block copies — visible as a one-frame tear; DMA is a known
future simplification). While a task is visible, its slot 2 *is* page
10, so all screen and sysvar writes of the running task land directly
on the display.

## 3. The task model

### 3.1 Task Control Blocks

The kernel keeps an array of 16 TCBs, 48 bytes each, at `KTCB +
id*48` on page 16. The essential layout:

| Offset | Field | Meaning |
|---|---|---|
| 0 / 2 | PC / SP | the parked program counter and stack pointer |
| 4 | REGS | the saved register frame (the full 11-word frame the tick pushes) |
| 22 | STATE | FREE(0) / READY(1) / PAUSED(3) / BLOCKED(5) |
| 23 | FLAGS | bit 0 = visible; bit 1 = spawn's drive digit |
| 24 | PAGES | 8 bytes: the task's page numbers for slots 2–7 |
| 32 | PRIVPG | the task's own (private) slot-2 page |
| 34/35 | IPCC/IPCK | the BLOCKED wake condition: channel + kind (publish/read) |
| 36 | LDNAME | the 11-byte 8.3 filename staged by a spawn-with-load |
| 47 | LDAUTO | the spawn typing-walk state counter |

There is no "running" state stored: the variable `k_cur` names the
running task; every other READY task is parked with its frame saved in
its TCB.

### 3.2 Task birth

A newborn task does not start in a crafted BASIC environment — it
starts *as a Spectrum*. The kernel allocates the pages, zeroes the
memory, fabricates a minimal startup frame (SP = $FF28, PC = $0000)
and marks the task READY. When the scheduler first resumes it, the
stock ROM cold-start code runs *inside the new memory image* and builds
the whole interpreter exactly as the machine does at power-on: the
sysvars, the channel area, the system channels, the "1982 Sinclair"
banner (ours reads `V1xx NEXTMT MULTITASKING OS`). This is why every
task behaves like a fresh machine: because it genuinely is one.

A spawn-with-load (`TASK_N "0:NAME.TAP"`, USR 1344 with a filename)
stages the parsed 8.3 name and drive in the TCB; once the newborn has
verifiably parked at its command prompt, the kernel seeds the
keystrokes of `LOAD "d:NAME.TAP"` into its editor (one key per ROM
consumption, through the stock LASTK/FLAGS2 keyboard path) and
rewrites only the saved PC to the ROM's own input-line execution site
($1300). The child's *own* interpreter then parses, loads and — if the
TAP header carries a start line — auto-runs the program, exactly like a
typed LOAD.

### 3.3 Task death and errors

A killed task frees its TCB and pages (killing must always leave at
least one READY task). Runtime BASIC errors keep stock Sinclair
semantics: the error is raised through the stock report machinery on
the offending task's own plate, so a failing task parks at its own
`R`/`F`/`B`... report with the program stopped — other tasks are not
affected, and the erroring task can be switched to, examined and
killed like any other.

## 4. Time and scheduling

### 4.1 The tick

The 50 Hz interrupt lands in the patched tick stub ($0038). The tick:

1. **parks** the interrupted task: SP and the full register frame are
   stored in its TCB (the frame's PC word at SP+22 is the authoritative
   parked PC);
2. **latches** a wild-park: if the SP is outside the legal $E000-$FFFF
   band, the parked PC is latched to the page-12 diagnostic cells —
   the resume guard refuses such a resume rather than derailing the
   machine;
3. **bumps** the task's subjective time (FRAMES at $5C78 on its plate);
4. **services the keyboard**: with page 10 in slot 2 and IY at $5C3A,
   the stock KEY-READ ($02BF) runs for the *visible* task only;
5. **wakes IPC** (`k_ipc_wake`): every BLOCKED task whose condition is
   satisfied becomes READY, with its result injected into the saved
   frame;
6. **checks spawn walkers** (`k_spawn_check`): the typing-walk state
   machine (see 3.2) advances;
7. **picks** the next READY task (pure round-robin over all TCBs),
   remaps slots 2–7 from the incoming task's page list, restores its
   frame and returns into it.

Interrupts are disabled for the whole tick (and for the duration of
any syscall), which keeps every kernel operation atomic; the price is
that a long uninterruptible operation (the 48K zero-fill at task
birth, a whole-sector SD read) stalls all tasks for its duration.

### 4.2 Park detection

Several kernel mechanisms need to know that a task has *settled*
somewhere (parked at the prompt, blocked, looping the statement
editor). They all use the same pattern: the tick samples the parked PC
out of the saved frame and counts consecutive ticks spent inside a
known address band. The spawn walker, for instance, requires eight
consecutive in-band samples (the statement-execution band $1500-$1BFF
plus the whole $10xx keyboard/editor page — the 10N fix: the parked
editor *loops through* KEY-INPUT, and counting only the statement band
made the arm depend on sampling-phase luck). Any out-of-band tick
restarts the counter. This persistence-count pattern is deliberately
deterministic: it cannot false-arm during transient ROM passages that
never spend eight ticks in the band.

## 5. The syscall interface

### 5.1 Stubs and dispatch

Every kernel function is reachable from BASIC through a USR stub in
slot 0 (never remapped): TASK_CREATE at $04F0, TASK_SWITCH_VISIBLE at
$04FA, TASK_KILL at $0504, TASK_INFO at $050E, TASK_PAUSE at $0518,
TASK_RESUME at $0522, IPC_PUBLISH at $052C, IPC_READ at $0536,
SPAWN_RUN at $0540, LOAD_BAS at $054A, SAVE_BAS at $0554, CAT_TAP at
$05C5. Each stub does `DI / PUSH AF / NEXTREG $51,16` and jumps into
the kernel dispatcher; the return stub (`k_sysret`, $04EA) maps the
ROM back into slot 1, re-enables interrupts and returns. The
dispatcher performs a full defensive save (all registers including the
alternate set and I), so machine-code callers keep everything except
the documented result.

### 5.2 The parameter block

Parameters ride in the **plate block**: cells at $5B00+ of the *calling
task's own slot-2 page* (BASIC reaches them with `POKE 23296` and
friends):

| Cell | Used by |
|---|---|
| $5B00 (23296) | target id / selector / channel ($FF = caller) |
| $5B01 | type, or IPC value byte |
| $5B02/$5B03 | CODE start, or IPC mask lo/hi (16-bit, tasks 0–15) |
| $5B04/$5B05 | CODE length |
| $5B06 | drive digit from a `d:` filename prefix |
| $5B1F | name source: 0 = string variable `f$`, 1 = inline |
| $5B20 | the 11-byte 8.3 filename when inline |

### 5.3 Functions and results

| fn | Call | USR |
|---|---|---|
| 1 | TASK_CREATE — bare task birth | 1264 |
| 2 | TASK_SWITCH_VISIBLE — rotate or select the screen | 1274 |
| 4 | TASK_KILL | 1284 |
| 5 | TASK_INFO — the K_INFO selectors (id, masks, lasterr, ...) | 1294 |
| 7 / 8 | TASK_PAUSE / TASK_RESUME | 1304 / 1314 |
| 9 / 10 | IPC_PUBLISH / IPC_READ | 1324 / 1334 |
| 11 | SPAWN_RUN — create + optional load | 1344 |
| 12 / 13 | SAVE_BAS / LOAD_BAS (fn 13 is keyword-LOAD-only; its USR 1354 entry was removed — it returns NOSYS) | 1364 / — |
| 14 / 15 | CAT_TAP / CAT_LIST (the CAT keyword's chunked walk) | 1477 / — |
| 16 | ERASE | — |
| 17 | TASK_CONTROL (pause/resume/show via TASK_C) | — |

Results come back in BC. A failed syscall returns `$FF00|code` from
BASIC (the program *continues*) and sets carry with the code in A for
machine-code callers. The codes: 1 NOSYS, 2 BADID, 3 BADST, 4 NORES
(no free TCB/pages), 5 IO, 6 NOFILE, 7 BADNAME, 8 NODRIVE. The last
error is *sticky* (kept until the next failure, not cleared by
success) and readable as `K_INFO 7`.

The two error philosophies meet here by design: **statement keywords**
(SAVE with a bad name, a refused drive prefix) raise genuine Sinclair
reports (`F Invalid file name`, `O Drive# needed`, `R Save error`) and
stop the program on the task's own plate; **expression/USR paths**
(TASK_N, RECV, USR saves) never stop the program — they hand the caller
the `$FF00|code` value to test.

## 6. The keyword layer

The custom commands are not new code bolted on top — they are
*rebadged stock machinery*, reached through four coordinated tables:

1. the **token table** ($0095): display names. CLOSE# → TASK_C, FORMAT →
   REBOOT, MOVE → SEND, VERIFY → RECV, OPEN# → TASK_N, LLIST → TASK_L,
   MERGE → K_INFO — same token bytes, new words;
2. the **syntax tables** ($1A48): what a statement accepts — e.g.
   REBOOT became a bare class-00 command, TASK_C a two-parameter class-08;
3. the **scanning function table** ($2596): TASK_N, RECV and K_INFO live
   here as value-returning expression functions;
4. the **key tables** ($0205): the E-mode digit layer types the new
   tokens from the keyboard.

Behind the keywords sit small **trampolines** in documented dead-ROM
ranges, each preserving the stock stack contract (STMT-RET on the
stack, the syntax-check/run split respected):
`drv_parse/drv_tail` (the `d:` prefix eat + the 8.3 name gate on every
SAVE/LOAD/ERASE name), `ld_tramp` (every SAVE-ETC tape call diverted to
the kernel engine, with `sv_chk` raising report R when a keyword save
fails), `cat_num`/`cat_tramp` (CAT's drive operand and the chunked
CAT/TASK_L listing), `taskc_stub`, `erase_stub`, `taskl_stub`. The
kernel-side twin of the name rules is `k_name_arg`: the single name
parser every kernel name consumer calls (trailing `.TAP` trimmed,
1..8-character base, extension forced to TAP, ERR_BADNAME on
refusal).

## 7. IPC — SEND and RECV

16 byte-wide channels, 0–15. A `SEND ch,val,mask` publishes one byte
to *every* task whose bit is set in the 16-bit mask (POKE 23296-style
parameter cells, little-endian across two bytes for tasks 8–15). The
publisher **blocks** until every addressed task has read the byte; a
`RECV ch` **blocks** until a byte is pending for this task. Both park
the task as BLOCKED with the wake condition in TCB_IPCC/TCB_IPCK.

The wake happens in the tick (`k_ipc_wake`): it walks all 16 TCBs,
finds BLOCKED tasks whose condition is now satisfied, marks them READY
and *injects the result directly into the saved register frame* — the
byte arrives in the woken task's BC/AF as if the syscall had just
returned. A blocked task consumes no scheduler time, so an
all-tasks-blocked machine idles cleanly at the tick, and its (frozen)
screen stays inspectable through the DRIVE button — the button
rotates over READY, BLOCKED and PAUSED tasks alike, only the
`TASK_C`/USR 1274 switch still selects READY targets.

## 8. Storage

### 8.1 The module runner

The SD/FAT/TAP engine is too large for the kernel page, so it lives as
a **page-17 module**: the runner (`k_modrun`) swaps slot 7 to page 17,
enters the module's entry point and restores the mapping on return.
The engine keeps its own state in kernel cells; the sticky card-select
survives across calls so repeated operations on the same card skip the
re-init. Sector reads/writes go through the same primitives for
everyone: the LOAD engine, the CAT type pass and the save/erase
walkers.

Two cards are supported: drive 0 (the internal SD slot image) and
drive 1 (the external card slot), selected per filename prefix or per
CAT operand, FAT16 and FAT32 both walked via cluster chains.

### 8.2 LOAD / SAVE / ERASE / CAT

- **Names**: `d:` prefix (mandatory, drive 0/1), base 1–8 characters,
  optional explicit `.TAP`, never a silent truncation. Keyword path
  raises report F; USR path returns ERR_BADNAME (65287).
- **LOAD** types: BASIC programs (auto-run if the TAP header carries a
  start line — the stock NEWPPC arm), SCREEN$ (painted straight to the
  visible screen), CODE and the two DATA array forms, stock semantics.
  The engine makes room exactly as the stock LD-CONT does (the payload
  is *moved past* the live workspace before landing, `k_mkroom`), and
  the post-load settle (`k_fixup_prog`) rebuilds VARS/E_LINE/CH_ADD and
  arms the auto-run on the *target* task's plate. The current cap: a
  payload may not reach past $DFFF (33K).
- **SAVE** mirrors it: programs (optionally `LINE n` — the auto-start
  rides in the TAP header), SCREEN$, CODE, numeric and string arrays.
  A failed keyword save stops the program with a report (F or R); a
  failed USR save leaves the code in K_INFO 7.
- **CAT** prints chunked listings: 23-byte slots (8-char base — the
  `.TAP` never shows — a 5-digit size, `*****` over 65535, and a
  7-char type word read from the file's own tape header: PROGRAM /
  NUMBERS / STRINGS / SCREEN / CODE / CORRUPT).
- **ERASE** removes a single `.TAP` file; it is TAP-only by design.

### 8.3 The spawn+load chain

The pieces compose: `TASK_N "0:NAME.TAP"` creates the task, stages the
name, and the tick's typing walk (3.2) makes the newborn type the LOAD
itself. The load targets the child's own memory, the settle arms the
auto-run on the child's plate, and the child's first statements run —
all without the parent touching the child's machine state mid-flight.
This chain (spawn → park-confirm → seed → type → load → settle → run)
is the most delicate machinery in the ROM; the persistence-count
arming (4.2) is what makes it deterministic.

## 9. Input and the DRIVE button

The keyboard is serviced once per tick for the *visible* task only
(the stock KEY-READ against page 10's sysvars), so typing always
reaches the screen you are looking at, and BREAK parks the program of
the task that sees it with stock semantics. (A known open item: in
some windows a BREAK can reach a task other than the one on screen —
roadmap 9.)

The DRIVE button (the Next's extra key, NextReg $10 bit 1) rotates the
visible task round-robin. A press paints the new task id in the bottom
right corner for half a second, then restores what was there; further
presses during the flash are swallowed (the simpler 2c redesign —
blocking the switch inside the flash window removed the whole class of
restore-race bugs). Rotation covers every existing task: RUNNING,
PAUSED and BLOCKED alike — a waiting task's frozen screen is always
inspectable.

## 10. Boot and build

A .NEX file (header + 8K banks from file offset $200, loaded into the
expansion RAM by the Next's loader) boots the machine at 28 MHz; the
kernel factory births task 0 exactly like any other task, marks it
visible, and the stock cold start draws the banner `V1xx NEXTMT
MULTITASKING OS` — xx is the build id from `buildid.txt`, burned
consecutively per ROM build (failed builds burn their id too, so every
id that ever existed stays unique).

Build discipline (`build.sh`): the ROM assembles from the pristine
48K image plus patches, every patch range is whitelisted (rrange), and
structural asserts verify the seams (trampoline bytes, report-code
sequences, stock bytes that must stay stock).

## 11. Verification

The ROM is developed against a purpose-built TypeScript emulator
(`emulator/`) that models the Z80, the MMU, the NextRegs, the keyboard
matrix, the DRIVE button, the SPI/SD layer and FAT filesystems —
golden suite 92 tests, including a headless run of the full MTTEST
regression program through the same typing layer the terminal UI uses.
The hardware ritual then replays MTTEST with its interactive gates on
the real machine. The test programs (`tests/src/`) double as
executable documentation of every feature described here.
