# NextMT regression suite (M4)

A re-usable on-device test suite. The programs are plain 48K BASIC sources
in `src/`; `tools/mktap.py` tokenizes them into stock `.tap` files in
`tap/` (TAP format, so they also load in emulators and on a real 48K).

Only three files are needed to run the suite: `MTTEST.TAP`, `MTCHLD.TAP`
and `MTIN.TAP`. The other `.TAP` files in the directory are one-off
experiments and probes from past debug sessions.

## Files

| File | Role |
| --- | --- |
| `tap/MTTEST.TAP` | main runner — load into task 0 and `RUN`. Non-autostarting, hence the `RUN` |
| `tap/MTCHLD.TAP` | generic test child (SPAWN_RUN target): command on IPC ch1, result byte on ch0 |
| `tap/MTIN.TAP` | LOAD target: prints `LOAD-IN-OK`, posts marker on ch0 |

## Deploying and running

1. Copy `MTTEST.TAP`, `MTCHLD.TAP` and `MTIN.TAP` into the root of the
   SD card in drive 0. For the drive-1 tests, also copy `MTIN.TAP` into
   the root of the card in drive 1 (with no card in drive 1, or no
   `MTIN.TAP` on it, those tests fail).
2. Boot NextMT fresh, and at the task-0 prompt: `LOAD "0:MTTEST"` then
   `RUN`. The extension may be left off; MTTEST is not autostarting,
   which is why the `RUN` is explicit.
3. Let it run untouched. The suite prints `PASS`/`FAIL` per test and a
   summary (`PASS: n FAIL: m` / `ALL TESTS PASSED`), then pauses so the
   verdict stays readable. There are NO skip guards: a child in an
   unexpected state fails its tests outright, and a dead child freezes
   the suite at the blocking read — the frozen screen IS the failure
   report.
4. Three points need an observer (each gated by PRESS ANY KEY):
   - Saver plate: switch to the spawned saver task with the DRIVE
     button. It must sit parked on `F Invalid file name` — a silent
     `0 OK` there is a failure.
   - CAT: the root listing shows name, size and type per line (no
     .TAP column); every file type should read TAP, CODE, STRING or
     NUMBER.
   - Final LOAD (destructive by design): `LOAD "MTIN.TAP"` reloads
     task 0 and should print `LOAD-IN-OK` and `MTIN DONE r=0`.

## What it covers

- INFO selectors 1-8 (whoami, screen owner, existing/running/paused/blocked
  masks, last-error code, SD/FAT status) plus x=20; x=0 and the retired
  hunt probes (x=9 and up) return FF02
- `$FFxx` error returns: every error-mode test asserts the exact code
  (FF01..FF07 = 65281..65287), and INFO x=7 (last error) is checked after
  several failures
- CREATE / SWITCH (incl. bad id) / PAUSE / RESUME (incl. already-paused,
  bad id, screen-owner lockout refusal) / KILL (bad id, self, real kill,
  double kill)
- IPC error modes: wrong half, self in mask, nonexistent target; blocking
  publish/read round trip; blocked mask (x=6) visible while a child waits;
  wake by publishing to the child's channel; child-reported error low
  bytes (kill-self -> 3, missing file -> 6). The child-state probes print
  the ready/blocked masks before each blocking read (cmd6/cmd2); the
  reads themselves are unconditional since 31DI
- SPAWN_RUN: spawn error on empty `f$`; successful spawn = create + SD
  load + auto-RUN of the child
- LOAD_BAS (USR 1354) is REMOVED from the BASIC API (2026-12-18).
  History: retired from the suite at 292023 (the run froze at the
  child's first 1354); a later probe showed the far load worked (into
  a booted task) but never auto-starts, and the near auto-start entered
  at a stale line -- kill + TASK_N covers the use case, so the USR
  entry now returns $FF01 (ERR_NOSYS). fn 13 stays in the kernel
  (the keyword LOAD dispatches it). Loading a BASIC file into a task
  is covered by SPAWN_RUN
- CAT_TAP (USR 1477): root file count > 0; keyword `CAT` prints the SD
  root listing just before the final destructive test
- drive 1 (second SD card): select via INFO x=20 (previous card
  returned), CAT the drive-1 root (count > 0 and x=8 status
  re-derived for the new card), then switch back to drive 0
  (previous card = 1)
- keyword `LOAD "f"` auto-run into the caller (final, destructive test)
- SAVE_BAS (USR 1364): phase 2 stub returns FF01 (65281)

## Regenerating the .tap files

    # MTTEST is non-autostarting (load, then RUN); MTCHLD/MTIN autostart at line 10
    python3 tools/mktap.py tests/src/MTTEST.BAS -o tests/tap/
    python3 tools/mktap.py tests/src/MTCHLD.BAS tests/src/MTIN.BAS --start 10 -o tests/tap/

## IPC protocol used between runner and child

- Channel 0: child -> runner results. Child: `POKE 23296,0: POKE 23297,res:
  POKE 23298,1: LET x=USR 1324` (mask $01 = task 0). Runner:
  `POKE 23296,0: LET r=USR 1334`.
- Channel 1: runner -> child commands, mask = 2^childid.
- cmd 8/9/2 are the kill probes, all DEFERRED to the KILL PHASE after
  the IPC tests (291959 decoupling): the spawn+IPC path runs with
  ZERO kills ever executed, so a corrupt child pins the spawn/load
  or IPC engine, never a kill. 8 = refused kill of a nonexistent
  target (marker 88), 9 = real kill of a sacrificial victim task the
  runner creates first (marker 99), 2 = the child's self-kill
  (target `me`, refused $FF03, lo byte 3). 292023 id layout (task a
  stays alive, no h since USR 1354 is retired): a=1, keeper=2,
  child=3, victim=4 -- the victim is created BEFORE kill a so slot 4
  is deterministic; MTCHLD's cmd-9 target is the hardcoded 4.
  292040 ORDER: cmd 2 runs BEFORE cmd 9 (if the handshake passes
  there and the run breaks only after cmd 9's real kill, the
  child's USR 1284 real-kill path is the corruptor), and the
  runner's kill child is moved to AFTER the summary -- the child
  stays alive through the whole suite, so if the verdict prints and
  the run derails only past the kill, the kill path corrupts the
  caller's own bytes (292032/292040: the runner skipped line 366's
  print and died with "Out of screen, 369:2" right after kill
  child).
  The old look #2 (switch to the child's screen + `PAUSE 0` while
  the child is VISIBLE) was suspected of corrupting both tasks'
  sysvars and removed at 292032 -- but 292040 reproduced BOTH
  failures without it, so that theory is DISPROVEN; the interlude
  stays out anyway (never pause with another task's screen
  switched in), and the real suspect is the kill path.
- cmd 7 is the whoami probe (291906: posts the child's own PEEK of
  $5B00 after POKE 23296,1, then the whoami HIGH BYTE -- whob=255
  means $FF02 ERR_BADID); it runs in the IPC phase.
- cmd 10 (the program-checksum probe) is RETIRED (291960, user call:
  stop debugging the tooling -- the probe itself kept hanging and
  never delivered a verdict; revisit later). All MTCHLD prints are
  PRINT AT-positioned (rows 20-21: K, c), so the child can never hit
  Scroll? from its own output. MTCHLD is a short-line layout (291933):
  every cmd is `IF c=x THEN GOSUB y` into a few 2-3-statement lines,
  so an on-screen report names the exact broken statement. The
  `PAUSE 0` photo points (PRESS ANY KEY) always run with the RUNNER
  visible -- never with the child's screen switched in.
- A freeze right after `PASS blocked mask` means the spawned child
  never reached its first ch1 read or its LOAD failed -- check the
  card's MTCHLD.TAP is the fresh build (2666-byte tap); the runner's
  next action is the cmd-1 roundtrip, so a healthy child responds
  within a second.
- cmd 2 posts THREE ch0 messages: the child's whoami, then marker 55
  (proving it survived the publish-wake resume), then its self-kill
  result byte. The runner reads three times with mask probes between
  (cmd2/cmd2c), so the freezing read names the failing stage exactly
  (291906: whoami healthy (whob=0), both kill flavours work (88/99),
  read 1 passes, the child spins before the post-kill post).
- A "keeper" task stays READY during the IPC tests: with only two tasks,
  synchronous blocking IPC would refuse to block (lockout safeguard), so
  the runner creates one first.
