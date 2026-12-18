# NextMT v1 — the multitasking ZX Spectrum

### A user guide in the tradition of the classic Sinclair manuals

---

## Contents

1. Meet NextMT
2. Tasks — several Spectrums in one
3. The keyboard — old commands, new jobs
4. First steps — a five-minute tour
5. Managing tasks — TASK_N, TASK_C, TASK_L
6. Talking between tasks — SEND and RECV
7. Disc operations — CAT, LOAD, SAVE, ERASE
8. General commands — REBOOT, NEW, and friends
9. Technical corner — error codes and the underlying interface

---

## 1. Meet NextMT

A standard ZX Spectrum runs one program at a time. **NextMT runs up to a
dozen at once** — and you decide which one you are looking at.

Switch on a NextMT machine with the NextMT v1 ROM loaded (the file
`NEXTMT_v1.nex`, started the usual way) and after a moment the familiar
1982 start-up screen appears. At the bottom of the screen the banner
reads:

```
© V100 NEXTMT MULTITASKING OS
```

That © and the V100 are NextMT's signature: V1 is the version, 00 the
build. Everything else looks and behaves like the Spectrum you know —
because it *is* the Spectrum you know.

**What NextMT is based on.** NextMT v1 is the original 1982 Sinclair
48K BASIC ROM, patched in place — not a rewrite and not an emulator. The
BASIC, the editor, the character set, the error reports and the whole
look-and-feel are untouched Sinclair code. The patch adds a small
scheduler (the *kernel*) that lives in memory the original ROM never
used, and repurposes a handful of ROM commands that a ZX Spectrum Next
with an SD card no longer needs (FORMAT, MOVE, VERIFY, LLIST, OPEN # and
CLOSE #). Each of those now does a multitasking job — chapter 3 has the
full translation table from the old words to the new commands.

**What it can do:**

- Run up to **12 programs at once** on a standard 1 MB Spectrum Next
  (16 task slots; more memory allows more). Each program is a
  complete, private 48K Spectrum. When memory really is exhausted, a
  new task is refused with error 4 (see chapter 8) instead of
  half-appearing.
- Switch between their **screens** at the touch of a button, while they
  all keep running.
- Let programs **pass messages** to each other while they run.
- **Load, save and catalogue** programs directly on the SD card — for
  yourself, or straight into a freshly created task.
- Do all of it from ordinary BASIC, with ordinary-looking commands.

**What it does not (yet) do:** directories and long file names (files
live in the root of the card, in 8.3 format); the old tape-era MERGE
word has been given a new job as the `K_INFO` function (chapter 9).

---

## 2. Tasks — several Spectrums in one

NextMT calls each running program a **task**. Every task is a private,
complete 48K Spectrum: its own screen, its own system variables, its
own BASIC program, its own variables and its own machine stack, all
living in memory the other tasks cannot see and cannot touch.

Tasks take turns in a fast round-robin (50 times a second). No task
ever stops because another one runs: they all advance, a slice at a
time. A task does not even stop when it is waiting — a program that
waits for a message simply parks, and other tasks use the freed time.

**The screen.** Only one task's screen is actually displayed — the
*visible* task. Switching the screen never switches execution. When you
flip to task 3, task 1 keeps printing, calculating and drawing on its
own (invisible) screen; when you flip back, you see everything it did in
the meantime.

**Task ids.** Tasks are numbered 0 to 15. Task 0 is created at boot and
owns the screen at start-up. New tasks get the first free number.

**The DRIVE button.** The small button on the machine's case marked
DRIVE (next to the SD slot) becomes a screen flipper: every press hands
the screen to the next task that is running, waiting or paused. A number flashes for half a second in the corner — the id
of the task you are now looking at — then the display restores whatever
the task itself has printed there.

---

## 3. The keyboard — old commands, new jobs

The keyboard is the keyboard you know. But a Spectrum with an SD card
no longer needs every word the 1982 ROM shipped with, so seven commands
were given new jobs. The words sit on the same keys and are typed
exactly the way they always were — they just mean something else now:

| The key used to type | Now types | What it does now |
|---|---|---|
| `OPEN #` | `TASK_N` | Creates a new task and returns its id — with `"file"` it creates and loads |
| `CLOSE #` | `TASK_C` | Controls a task: end, pause, resume, show |
| `MOVE` | `SEND` | Posts a byte to other tasks over a channel |
| `VERIFY` | `RECV` | Receives a byte from a channel (used in expressions) |
| `FORMAT` | `REBOOT` | Restarts the whole machine |
| `LLIST` | `TASK_L` | Lists all tasks with their status |
| `MERGE` | `K_INFO` | Reads kernel information in expressions: `LET e = K_INFO x` (the INFO call of chapter 9) |

Each has its own section in the chapters that follow. If an old
program of yours uses one of the original words, it will behave
differently now — the tokens are the same bytes, only their meaning
moved on.

A second group keeps its name but gained a new job — no new keys
needed, just a card instead of a tape:

| Command | On a 1982 Spectrum | On NextMT |
|---|---|---|
| `LOAD` | loads from tape | loads from the SD card |
| `SAVE` | saves to tape | saves to the SD card |
| `CAT` | needs extra hardware | lists the `.TAP` files on a drive |
| `ERASE` | needs extra hardware | deletes a file from the card |
| `NEW` | clears the whole machine | clears only the calling task |

---

## 4. First steps — a five-minute tour

Start fresh (switch on, or type `REBOOT` if you are already running
NextMT). You are task 0. We will create a second task, give it a screen
and a job, talk to it and clean up — all in six commands.

**1. A new task.** Type:

```basic
LET t = TASK_N
```

TASK_N means "new task". It creates a fresh, empty task — a brand-new
Spectrum showing its own welcome banner and start-up prompt — and
returns its task number. After the command, `PRINT t` gives `1`.

**2. Look at it.** Type:

```basic
TASK_L
```

TASK_L lists all tasks and what they are doing:

```
00 SCREEN
01 RUNNING
```

Task 0 has the screen (you are looking at it); task 1 is running.

**3. Flip to it.** Press the DRIVE button. The corner flashes `1` and
you are now looking at task 1's screen — a pristine Spectrum. Type a
little program there:

```basic
10 FOR i=1 TO 10000: PRINT AT 1,1;i: NEXT i
```

**4. Run it there and come back.** Type `RUN`, press DRIVE to return to
task 0 — and back and forth a few times while it counts. Neither task
stops for the other.

**5. Give it a program from the card.** (Skip if you have no card handy.)
Type:

```basic
LET t2 = TASK_N "0:MYPROG"
```

This creates *and loads*: NextMT makes a new task, reads the file
`MYPROG.TAP` from drive 0's SD card into it, and runs it if the file was
saved with a start line. If the file has no auto-start, the new task
sits ready at its prompt with the program `LIST`ed in — a plain `RUN`
starts it.

**6. Clean up.** Type:

```basic
TASK_C t,1
```

TASK_C means "task control"; the second number says what to do. Number
1 means *end the task*: task t is stopped and its memory returned. If
the task you end owned the screen, the screen comes back to you.

That is the whole idea. The rest of this manual is detail.

---

## 5. Managing tasks

### TASK_N — a new task

`TASK_N` is used wherever a number can stand — after `LET`, in a
`PRINT`, anywhere BASIC accepts an expression:

```basic
LET t = TASK_N                  REM a new, empty task
LET t = TASK_N "1:MYPROG"       REM a new task, loaded from the card
PRINT TASK_N                    REM works too -- but then the id is lost
```

- The new task is a complete fresh Spectrum: empty program, no
  variables, its own screen, waiting at its prompt.
- The result of the expression is the new task's id (0-15) — always
  store it (`LET t = ...`), it is your only handle on the task.
- With a filename, the task is created *and* the file loaded into it,
  in the background. Your own screen stays where it is. The name
  follows exactly the same rules as `LOAD` (chapter 7): a drive prefix
  `0:` or `1:`, a bare name means `.TAP`, capital or small letters make
  no difference. If the file was saved with an auto-start line it runs
  by itself; otherwise the new task waits with the program ready to
  `RUN`.
- If something goes wrong, the value is an error number instead of a
  task id (65287 for a bad name, 65286 for a file that is not there —
  see chapter 9).

### TASK_C — end, pause, resume, show

`TASK_C` takes two numbers: the task id and what to do with it.

| Command | Meaning |
|---|---|
| `TASK_C t,1` | **End** task t: it stops forever and its memory is freed |
| `TASK_C t,2` | **Pause** task t: it keeps its memory but gets no time |
| `TASK_C t,3` | **Resume** task t: it runs again where it left off |
| `TASK_C t,4` | **Show** task t's screen (running tasks only) |

- Ending the visible task hands the screen back to the task that typed
  the command.
- Pausing is freezing: variables, screen and program counter stay
  exactly as they are, and `TASK_C t,3` continues as if nothing
  happened.
- Pause your *own* task and you can never resume it yourself — another
  task must do that for you. For the same reason NextMT refuses to
  pause the task that owns the screen: you could lock yourself out.
- A few things are refused: ending a task that does not exist, ending
  *yourself* (ask another task to end you), ending the last remaining
  task, pausing a task twice. The command never stops your program
  with an error; you can read the refusal afterwards (chapter 9).

### TASK_L — the task list

```basic
TASK_L
```

prints one line per existing task, in id order, for instance:

```
00 SCREEN
01 RUNNING
02 BLOCKED
03 PAUSED
```

- `SCREEN` — this task owns the screen you are looking at.
- `RUNNING` — alive and getting its turns.
- `PAUSED` — frozen by `TASK_C t,2`.
- `BLOCKED` — waiting for a message (chapter 6).

Inside a program, `TASK_L` prints at the current print position, like an
ordinary `PRINT`; typed on its own it clears the screen and lists the
tasks from the top.

### The DRIVE button

Every press shows the next task's screen — every task that is running,
waiting or paused takes its turn. A *paused* task stays frozen while
you look at it, and only `TASK_C t,3` brings it back to life. Nothing
stops or starts; you only change what you look at. A task id flashes
briefly in the corner to say where you landed.

> **Tip:** with two tasks it is a toggle; with many, it is a conveyor
> belt — keep pressing until you are home.

---

## 6. Talking between tasks — SEND and RECV

Tasks are private Spectrums, but private does not mean silent. NextMT
gives every task access to a set of **16 channels** — numbered 0 to
15 — over which tasks can send each other **one byte at a time**. Any
task may use any channel; the channels are a shared notice-board, not
private property.

### SEND — post a byte

```basic
SEND 1,42,4
```

posts the value 42 on channel 1, addressed to the tasks named in the
*mask* — the third number. In the mask, bit n belongs to task n, so the
mask is simply 2 to the power of the task id:

| Mask | Addressed to |
|---|---|
| 1 | task 0 |
| 2 | task 1 |
| 4 | task 2 |
| 8 | task 3 |
| 256 | task 8 |

(And `4+8` = 12 would address tasks 2 *and* 3 together — add the rows
up.)

`SEND` then **waits** until every task it addressed has collected the
byte. That is the useful part: your program pauses until the message is
truly delivered, and meanwhile the other tasks (including the reader)
run.

### RECV — collect a byte

```basic
LET d = RECV 1
```

waits until somebody posts a byte on channel 1 *for your task*, then
returns it — 42 in the example above. A task can sit at a `RECV` for
seconds, minutes or hours; it costs nothing (it is BLOCKED, and shows as
such in `TASK_L`), and it wakes instantly when a byte arrives.

### A worked example

Task 0:

```basic
10 LET t = TASK_N          REM a fresh task, id 1
20 SEND 1,100,2            REM value 100 on ch 1, for task 1 (mask 2)
30 PRINT "delivered"       REM prints the moment task 1 has read it
40 LET d = RECV 0          REM wait for the reply
50 PRINT "task 1 says: ";d
```

Task 1 (flip over with DRIVE and type):

```basic
10 LET d = RECV 1          REM wait for a byte on channel 1
20 PRINT "I got ";d
30 SEND 0,d+1,1            REM reply on channel 0, addressed to task 0
```

Run task 0's program, flip to task 1 to start its program, flip back —
and watch both sides hand the value 100 back and forth.

### The rules of the road

- A channel holds **one** pending message; a new `SEND` on a channel
  whose last message was not fully collected is refused.
- You cannot send to yourself (you would wait forever).
- Every task in the mask must exist.
- One of the tasks must stay able to run: a send or receive that would
  leave nobody running (or able to wake up) is refused with error 65283.
- When a task is ended, its unread mail is cleared, so a waiting sender
  is never stuck forever.

Failed sends never stop your program — the statement quietly does
nothing. Chapter 8 shows how to ask why.

---

## 7. Disc operations — CAT, LOAD, SAVE, ERASE

NextMT uses the SD card the way the Spectrum used tape — but instantly.
Two drives exist: **drive 0** (the built-in slot) and **drive 1** (the
second card slot). Files are ordinary `.TAP` files in the card's root
directory, in the classic 8.3 format, fully interchangeable with real
Spectrums, emulators and NextZXOS.

**Every file name carries its drive as a prefix.** `"0:NAME"` or
"1:NAME" — the prefix says which card. A name without a valid prefix
stops the command with the ordinary BASIC report `O Drive# needed`.

**Names are forgiving.** Capital or small letters make no difference. A
bare name without extension means `.TAP`: `LOAD "0:MYPROG"` loads
`MYPROG.TAP`.

### CAT — look at the card

```basic
CAT 0          REM list the .TAP files on drive 0
CAT 1          REM ... on drive 1
```

The number is not optional: `CAT` on its own is refused — write
`CAT 0`. CAT clears the screen and lists the `.TAP` files, one per
line. Files that are not `.TAP` (system files, `.NEX` programs) stay
out of the way — you see what you can load.

Every line shows the file's name, its size in bytes and what kind of
file it is, read straight from the file's tape header:

```basic
E2LOAD     43 PROGRAM
SHOT16   6937 SCREEN
```

The `.TAP` extension is not shown — every file the listing can show is
one anyway.

The type word tells you what the file is: `PROGRAM` (a BASIC program),
`NUMBERS` (a numeric array), `STRINGS` (a character array), `SCREEN`
(a screen dump) or `CODE` (saved machine code). A file whose first
block is damaged — or that is not a tape file at all in spite of its
name — shows as `CORRUPT`; the listing never fails on it. A file
larger than 65535 bytes cannot fit the five-digit size column and
shows `*****` there instead.

### LOAD — read a file into this task

```basic
LOAD "0:MYPROG"                    REM a BASIC program; runs if auto-start
LOAD "1:PICTURE" SCREEN$           REM a screen image straight to the display
LOAD "0:CODEBLK" CODE              REM raw code; start and length from the file
LOAD "0:CODEBLK" CODE 30000        REM raw code; your start, file's length
LOAD "0:CODEBLK" CODE 30000,1000   REM raw code; your start and length
LOAD "0:NUMBERS" DATA n()          REM a numeric array into variable n
LOAD "0:LETTERS" DATA a$()         REM a string array into variable a$
```

- A BASIC program loads into *this* task and auto-runs if it was saved
  with a start line — exactly like tape.
- `SCREEN$` paints the loaded image straight onto your screen.
- `CODE` and `DATA` forms behave as the Sinclair manual describes them;
  a bare `CODE` without numbers takes the start and length recorded in
  the file.
- The base name is at most 8 characters; a `.TAP` extension may be
  written out (`LOAD "0:MYPROG.TAP"`) or left off — both load the same
  file, capital or small letters make no difference. A name that breaks
  the rule stops the line with report `F Invalid file name` — the ROM
  never silently shortens a name to make it fit.
- Limits: a file's code must land below $E000 (about 33K); and a
  program that *itself* loads further tape blocks with its own
  machine-code loader will not manage — that old trick is not (yet)
  served from the card.
- A failed `LOAD` does not stop your program; read the reason as
  chapter 9 shows.

### SAVE — write this task's work to the card

```basic
SAVE "1:MYPROG"                    REM this task's BASIC program
SAVE "1:MYPROG" LINE 1000          REM ...and auto-run it from line 1000
SAVE "1:PICTURE" SCREEN$           REM this task's screen
SAVE "1:CODEBLK" CODE 30000,1000    REM raw code: start,length
SAVE "1:NUMBERS" DATA n()          REM a numeric array
SAVE "1:LETTERS" DATA a$()         REM a string array
```

- The extension is always `.TAP`: `SAVE "1:MYPROG"` writes
  `MYPROG.TAP`. The base name is at most 8 characters; writing the
  `.TAP` yourself (`SAVE "1:MYPROG.TAP"`) is allowed and saves the
  same file. A base that is too long stops the line with report
  `F Invalid file name` — it is never silently shortened.
- Saving over an existing file simply replaces it.
- `LINE` gives the program an **auto-start**: after a `LOAD`, and in any
  task spawned with `TASK_N "1:MYPROG"`, the program runs from that
  line by itself — exactly like `SAVE ... LINE` on tape. A save without
  `LINE` simply loads and waits.
- The file is a plain, standard TAP file: real Spectrums and emulators
  can load it too.
- **A failed SAVE is a real BASIC error**: the program stops with a
  report — `F Invalid file name` for a name that breaks the rules,
  `R Save error` for a write that failed on the card. Nothing is more
  annoying than *thinking* you saved. (The old 48K would silently
  pretend success.) The technical corner tells you how to get the
  detailed code afterwards.

### ERASE — remove a file

```basic
ERASE "1:OLDFILE"
```

deletes the file from the card its prefix names (same naming rules,
bare name means `.TAP`; ERASE only ever erases `.TAP` files). Be as
careful as you always are with deletes. A failed ERASE (bad name, no
such file, no card) does not stop the program; the reason can be read
as in chapter 9.

### Loading into *another* task

To load a program straight into a brand-new task, you do not need LOAD
at all — `TASK_N "0:MYPROG"` (chapter 5) does create-and-load in one
go. The technical corner also shows a USR call for loading into an
*existing* task.

---

## 8. General commands

### REBOOT — start the world again

```basic
REBOOT
```

kills **every** task — including the one typing it — and rebuilds the
machine as at switch-on: a fresh task 0 with a clear screen and the
start-up banner. It never returns; nothing after it in your program
runs. Use it to get back to a known-clean state without touching the
power switch. The SD card is not affected.

> `REBOOT` sits where FORMAT used to be; you can still type
> `RANDOMIZE USR 1885` for the same effect.

### NEW — one task only

`NEW` keeps its Sinclair meaning — *this* task's program and variables
are cleared, a fresh prompt — but **only for the task that types it**.
Every other task carries on undisturbed. NEW is not a reset; to clear
the whole machine, REBOOT.

### What else is stock

Everything not in this manual is the original 1982 ROM: the editor,
the whole of BASIC, INK/PAPER/BORDER, DRAW, the reports, BEEP, the
works. The old MERGE word has become `K_INFO`, the kernel-info function
of chapter 9 — it belongs in expressions (`LET e = K_INFO 1`), not on a
line of its own. One caution for the multitasked life: the BREAK key
can disturb more than the task you are looking at — an area the
roadmap still has open.

---

## 9. Technical corner — error codes and the underlying interface

### Errors are numbers, not reports

The multitasking commands are built to run *inside programs*: a failed
command never raises a BASIC report and never stops the program (the
one exception is `SAVE`, which deliberately stops with report
`R Save error` — see chapter 7). Instead, every command communicates
through the **kernel syscall interface**: a result below 65280 means
success, and a failure is returned as the number **65280 + code**:

| Value | Code | Meaning |
|---|---|---|
| 65281 | 1 | unsupported function (e.g. a SAVE type this ROM cannot do) |
| 65282 | 2 | bad id or selector (task number out of range 0-15) |
| 65283 | 3 | target in no state to accept: does not exist, self-kill, pausing the screen owner, ending the last task, busy IPC channel, ... |
| 65284 | 4 | no room: no free task slot or no free memory pages |
| 65285 | 5 | SD card / FAT I/O error (no card, unreadable, timeout) |
| 65286 | 6 | file not found on the card |
| 65287 | 7 | bad or missing file name |
| 65288 | 8 | missing or invalid `0:` / `1:` drive prefix |

Where a command hands you a value (`LET t = TASK_N`, `LET d = RECV`),
the number simply arrives in your variable — test it:

```basic
10 LET t = TASK_N "0:MYPROG"
20 IF t >= 65280 THEN PRINT "spawn failed, code ";t-65280: STOP
```

Where the command is a silent statement (`TASK_C`, `SEND`, `ERASE`,
`LOAD`), the code is kept for you in the kernel's **last error**. Ask
for it with `K_INFO 7`:

```basic
10 SEND 1,42,64
20 LET e = K_INFO 7
30 IF e>0 THEN PRINT "SEND refused, code ";e
```

The last-error code is *sticky*: it survives until the next failing
call and is not cleared by success, so read it right after the command
you are diagnosing.

A failing `SAVE` (which does stop the program — report `F` for a name
that breaks the rules, `R` for a write that failed) can be
diagnosed the same way after the program stops: the code is there in
last-error, with **step codes** 65329+ naming the exact save phase that
died:

| Value | Save phase that failed |
|---|---|
| 65329 | SD init |
| 65330 | FAT init |
| 65331 | overwrite-erase scan |
| 65332 | overwrite erase |
| 65334 | guards / TAP template (65334 = nothing loaded to save) |
| 65335 | cluster allocation |
| 65336 | the card write itself |
| 65337 | free directory-slot scan |
| 65338 | directory entry create |
| 65339 | verify scan |
| 65340 | first-cluster compare |
| 65341 | size compare |

### INFO — ask the kernel

`LET r = K_INFO x` (typed on the old MERGE key, chapter 3) asks the
kernel a question and hands you the answer as a value. It works
anywhere a value works: `LET t = K_INFO 1` reads your own task id,
`PRINT K_INFO 3` prints the existing-tasks mask, `IF K_INFO 4 = 12
THEN ...` tests a mask inline. The question is picked by x:

| x | Answer (in r) |
|---|---|
| 1 | my own task id |
| 2 | which task owns the screen |
| 3 | which tasks exist: a 16-bit mask, bit n = task n |
| 4 | which tasks are running (existing, not paused) |
| 5 | which tasks are paused |
| 6 | which tasks are blocked on IPC |
| 7 | the last error code (0 = none since boot) |
| 8 | SD status byte: 128 + 2 if FAT32 + 1 if SDHC |
| 24 | the stage where the last LOAD attempt stopped (15 = success) |

(For completeness: the same call exists as a raw syscall, `USR 1294`
with the selector poked into 23296 — see "The underlying USR
interface" below. From BASIC you never need it; `K_INFO` does exactly
the same and is far easier to type.)

The masks are plain numbers built exactly like the SEND masks in
chapter 6: bit n belongs to task n. So if `m` is the existing-tasks
mask, `m` = 4 means task 2 exists, and `m` = 12 (4 + 8) means tasks 2
and 3 exist — add the powers of two of the tasks you care about, just
as with SEND.

ZX Spectrum BASIC has no bitwise operators, so to test one bit in a
program, use integer division:

```basic
LET b = INT (m/4) - 2*INT (m/8)   REM b = 1 when task 2's bit is set
```

(divide by the power of two of the task you want, then subtract twice
the division by the next power of two; what remains — 0 or 1 — is the
bit.)

### The underlying USR interface

Every keyword in this manual is a front for a documented syscall, so
programs that prefer raw numbers can use them directly. POKE the
parameter byte at address 23296 (some calls use 23297/23298 too —
always in the task making the call), then `USR <address>`:

| Address | Call | Result |
|---|---|---|
| 1264 | create a new task | the new task id |
| 1274 | switch screen: `POKE 23296,id` (255 = next task) | the id now visible |
| 1284 | end a task: `POKE 23296,id` | the ended id |
| 1294 | INFO: `POKE 23296,selector` | see the table above |
| 1304 | pause a task: `POKE 23296,id` | the paused id |
| 1314 | resume a task: `POKE 23296,id` | the resumed id |
| 1324 | publish: `POKE 23296,ch`, `23297,value`, `23298/23299,mask` | the channel |
| 1334 | read: `POKE 23296,ch` | the data byte |
| 1344 | create+load task from the name in `f$` | the new task id |
| 1354 | LOAD into a task: `POKE 23296,target` (255 = this task), name in `f$` | 0 |
| 1364 | SAVE this task: name in `f$`, `POKE 23327,0` | 0 |
| 1477 | catalogue into memory: the count, list at 23296 | the file count |
| 1885 | soft reset (same as REBOOT) | never returns |

The IPC publish mask is 16-bit little-endian across two bytes: POKE
23298 with the low byte (tasks 0-7) and 23299 with the high byte (tasks
8-15). For example, to address tasks 1 and 9 together: mask = 2 + 512 =
514, so `POKE 23298,2: POKE 23299,2`.

Machine-code programmers reach the same functions through the syscall
stubs in the always-present lower ROM, in the order of the table above:
TASK_CREATE at $04F0, TASK_SWITCH_VISIBLE at $04FA, TASK_KILL at
$0504, TASK_INFO at $050E, TASK_PAUSE at $0518, TASK_RESUME at $0522,
IPC_PUBLISH at $052C, IPC_READ at $0536, SPAWN_RUN at $0540, LOAD_BAS
at $054A, SAVE_BAS at $0554 and CAT_TAP at $05C5. Each stub expects
DI, preserves the full register set, returns the result in BC with
flags intact, and on failure sets carry with the error code in A. The
parameter byte lives at $5B00 of the caller's own page 2.

---

*NextMT v1 is the original Sinclair 48K ROM with the NextMT kernel —
built and verified on real ZX Spectrum Next hardware. For the project
history, the internal design documents and the test suite, see the
NextMT repository.*
