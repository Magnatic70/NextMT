; ---------------------------------------------------------------------------
; NextMT -- M4 milestone: the stable plain ROM (spec v0.8 §22; builds on the
; completed M2/M3 goals: §6 task factory, §9.1 display-page model with
; LDIR screen switch, §12 syscall interface)
;
; M4 starts as a fresh, plain-only ROM: the M2/M3 hunt instrumentation
; (NMT_DIAG traps, the NMT_REC octal recorder, the grace/stagger spawn
; experiments) is removed here -- src/nextmt_m2.asm keeps it for reference.
; This file carries:
;   * page allocator: bitmap over usable pages 0-95 (§4.1, R47); the free
;     pool is the hardware-proven {11, 20-95} (77 pages, 12 tasks' worth);
;     pages 0-9 are not handed out; fixed pages 10 and 12-19 pre-marked used
;   * task factory: allocate 6 private pages, zero-fill, fabricate the
;     startup context (SP = $FF28, PC = $0000) and hand the task to the
;     scheduler -- its first slice runs the ROM cold start, which
;     initializes the whole 48K interpreter itself (R32/§20.9: RAM-FILL
;     writes only $4000-$FFFF, i.e. the task's own slots, and the ROM sets
;     its own SP + I + FRAMES; verified against the ROM source)
;   * syscall interface (§12): ROM stubs in the dead tape block, callable
;     as `USR <addr>` from any task's BASIC; kernel dispatcher with the
;     full defensive save (R2/R53); parameters at $5B00 in the caller's
;     slot-2 page; results in BC; $FF00|code = error; carry + A = code for
;     machine-code callers (R65/R31).  USR protocol verified from the ROM
;     source: the routine is entered by an indirect RET with STACK-BC
;     ($2D2B) on the stack top; BC is the result; IY is re-initialized by
;     the ROM afterwards
;   * syscall set: TASK_CREATE (fn 1, USR 1264), TASK_SWITCH_VISIBLE
;     (fn 2, USR 1274), TASK_KILL (fn 4, USR 1284), TASK_INFO (fn 5,
;     USR 1294: who-am-i / who-owns-screen / task masks), TASK_PAUSE
;     (fn 7, USR 1304) and TASK_RESUME (fn 8, USR 1314), with the
;     §9.1 display-page model: page 10 mapped into the visible task's
;     slot 2, 2 x 8 KiB LDIR copies on switch (DMA is a later milestone,
;     R20/R56)
;   * ROM KEYBOARD service for the visible task every tick (§7.1 step D2,
;     R63): the visible task's live sysvars live on page 10, so k_tick
;     maps slot 2 to page 10, sets IY = $5C3A and calls $02BF with the
;     kernel in slot 1 -- verified: KEY-SCAN/K-TEST/K-DECODE are all
;     lower-half ROM code calling nothing above $1FFF
;   * scheduler: pure round-robin over all READY TCBs (§7); task 0 is
;     created by the same factory at boot, as the visible task (§13/R35)
;
; Known simplifications (documented, resolved in later milestones):
;   * syscalls run uninterruptible with DI: TASK_CREATE's 48 KiB zero
;     fill stalls the machine for ~2 ticks (R49)
;   * screen switch tears for up to a frame (LDIR); DMA later (R20/R56)
;   * on the error path only, the caller's A is replaced by the error
;     code (R31); every other register incl. alternates is restored
;   * no probe for expansion RAM: pages 96-223 treated as absent
;     (stock-1MB compatible, §4.1)
;
; M4 ROM patch map (byte-diff ranges, R4):
;   $0038-$0051  tick stub (as M1)
;   $0066-$0069  NMI stub (hard reset; LATER-CH+1 at $0074 untouched)
;   $04C2-$04E9  k_resume (as M1)
;   $04EA-$04EF  k_sysret: syscall return stub (ROM back into slot 1, EI,
;                RET) -- must live in slot 0: no kernel-page instruction
;                fetch after the restore (R17/R55)
;   $04F0-$04F9  USR stub TASK_CREATE          (fn 1; USR 1264)
;   $04FA-$0503  USR stub TASK_SWITCH_VISIBLE  (fn 2; USR 1274)
;   $0504-$050D  USR stub TASK_KILL            (fn 4; USR 1284)
;   $050E-$0517  USR stub TASK_INFO            (fn 5; USR 1294)
;   $0518-$0521  USR stub TASK_PAUSE           (fn 7; USR 1304)
;   $0522-$052B  USR stub TASK_RESUME          (fn 8; USR 1314)
;   $052C-$0535  USR stub IPC_PUBLISH          (fn 9; USR 1324)
;   $0536-$053F  USR stub IPC_READ             (fn 10; USR 1334)
;   $0767-$07BF  k_mkroom: the stock type-0 pre-move (make the payload's
;                room at PROG before the copy).  NOT one byte left of
;                $0605: $0605-$0735 is the LIVE SA/LD command syntax
;                machinery ($0625 name pad loop, $069D jp $075A); 31AD's
;                parse-breaking $0604 placement shipped and was caught
;                on hardware the same day.
;   $07D0-$07DB  erase_stub: the ERASE keyword handoff (drv_parse, then
;                the standard di/push-AF/NEXTREG/jump pattern, 31HT/HU)
;   $0811-$0813  31HU/6aa: drv_parse -- now a 3-byte JP drv_tail (the
;                body moved to the $396C filler: the band was full and
;                the 6aa .TAP trim + base gate never fit; $0814-$082D
;                revert to stock LD-CONTRL bytes, never executed).
;                cat_num ($082E, CAT's drive operand, patched into
;                $060F-$0610) stays -- the retired 31EO latch band
;   $0856-$085D  31JR sv_chk: the SAVE/LOAD keyword return check (3a)
;   $085E-$08A3  31JS sc_task: the $D3 TASK_N value-returning function
;                (roadmap 4c), in the retired latch band + the dead
;                tape-load control code
;   $386E-$38C7  31KH: the relocated S-LOOP-1 walk relay (cp $D3 ->
;                sc_task, cp $D5 -> sc_kinfo, cp $D6 -> sc_recv, then
;                the stock $2596 walk
;                replay; $2500's LD HL,$2596 -> JP sc_loop) plus sc_recv
;                (the $D6 RECV function, 4h) and send_stub (the SEND
;                statement front, 4g) -- all in the stock ROM's own dead
;                $FF filler $386E-$3CFF (1170 bytes, live code ends at
;                $386D; task context maps slot 1 = ROM high).  The old
;                $07A3-$07B5 relay home reverts to dead stock tape bytes
;   $392E-$3955  10c: sc_kinfo, the $D5 K_INFO value-returning function
;                (MERGE retired), in the dead filler after the 8c
;                wrapper's ROM halves, below the $39E0 spray strip
;   $3956-$396B  6a: cat_chunk, the shared chunk printer for the CAT
;                file listing (23-byte slots: base/size/type) and the
;                TASK_L lines (12-byte), same filler, below the strip
;   $396C-$39DF  6aa: drv_tail, drv_parse's relocated body (the d:
;                prefix eat + the .TAP suffix trim + the 1..8-char
;                base gate; report F "Invalid file name" on a bad
;                name), same filler, below the $39E0 spray strip
;   $0095-$0204  31KA: the token display table re-emitted (TASK_N at $D3
;                rides along; CLOSE # -> TASK_C at $D4, -1 byte; the walk
;                is count-driven, the dead byte at $0204 never read.
;                31KE 4f: LLIST -> TASK_L at $E1, +1 byte -- the re-emit
;                grows to $0204, MAIN-KEYS at $0205 stays clear.
;                31KH 4g/4h: MOVE -> SEND at $D1 (4 for 4, exact) and
;                VERIFY -> RECV at $D6 (6 -> 4; the -2 shrink pads
;                $0203-$0204 dead, the walk ends at COPY $0202).
;                10c: MERGE -> K_INFO at $D5 (5 -> 6; the +1 growth
;                consumes one 31KH pad byte, the blob stays flush at
;                $0205)
;   $006A-$0072  31KA: taskc_tail, the TASK_C bank-swap tail (the dead
;                stock NMI continuation; scanrefs zero references)
;   $08A4-$08B2  31KA: taskc_stub, the TASK_C keyword front (TWO-PARAM,
;                PB_TARGET/PB_TCTL stores, jp to the tail)
;   $1B02-$1B05  31KA: P-CLOSE: class $06 -> $08 (two comma-separated
;                numeric expressions), DEFW -> taskc_stub (CLOSE # retired)
;   $1B06-$1B08  31KC: P-FORMAT: the stock class-$0A entry becomes the
;                bare CLASS-00 [$00][DEFW stub_reset] (FORMAT retired,
;                token $D0 = REBOOT, roadmap 4e; the leftover stock byte
;                at $1B09 is dead -- the offsets table is indexed)
;   $1ADC-$1ADE  31KE 4f: P-LLIST: the stock class-$05 entry becomes the
;                bare CLASS-00 [$00][DEFW taskl_stub] (LLIST retired,
;                token $E1 = TASK_L; the next entry at $1ADF untouched)
;   $07DC-$07E7  31KE 4f (31KG: always CL_ALL, pmark's "copy CAT" call):
;                taskl_stub, the TASK_L keyword front in the retired
;                k_slotwit band (inside the 0767-07EF allowance)
;   $2500-$2502  31JS: S-LOOP-1's LD HL,$2596 -> JP sc_loop
;   $060F-$0610  31HU: the SAVE-ETC CALL $1C8C target -> cat_num (T_ADDR
;                $35 = CAT parses its own operand; 0-3 stock)
;   $0632-$0633  31HU: the SAVE-ETC CALL $2BF1 target -> drv_parse (the
;                d: prefix eaten before the $0648 10-char copy)
;   $1B14        31HU: P-CAT class byte $00 -> $0B: CAT rides CLASS-0B /
;                SAVE-ETC; the DEFW bytes return to stock (dead in a
;                1-byte class-0B entry)
;   $1B12-$1B13  P-ERASE DEFW -> erase_stub (the stock class $0A + $00
;                terminator at $1B10-$1B11 stay, 31HT)
;   $1B0A-$1B0F  31KH 4g: P-MOVE entry -> P-SEND: [$0A][$2C][$0A][$00]
;                [DEFW $1793] -> [$08][$2C][$06][$00][DEFW send_stub]
;                (an EXACT 6-byte fit; class-08 parses ch,val, $2C the
;                comma, class-06 the mask; the offsets byte $1A4B and
;                ERASE's entry at $1B10 untouched).  MOVE retired,
;                token $D1 = SEND.  $1AE1 (P-VERIFY, token $D6 = RECV)
;                stays STOCK: RECV is an expression function only, and
;                the class-0B byte is MERGE/BEEP chain territory
;                (see the P-RECV note at the entry)
;   $1539-$1554  boot banner (R73, as M0/M1)
;   $14FA-$1507  error message $17 ('O') repurposed: "Invalid stream" ->
;                "File exists" (31HA) -> "Drive# needed" (31HU phase 8:
;                the missing/invalid d: prefix refusal).  Same 14-byte
;                entry: ", " at $1537, the banner at $1539 and
;                PO-SEARCH's terminator walk all stay stock-identical
;
; M4 API as typed at any task's BASIC prompt (§13, Appendix A pattern):
;   LET t = USR 1264                  -> t = new task id (0-15)
;   POKE 23296,x: LET r = USR 1274    -> switch visible to task x
;                                        (POKE 23296,255 = the
;                                        round-robin switch; error if
;                                        task x does not exist)
;   POKE 23296,x: LET k = USR 1284    -> k = the killed task x's id
;                                        (killing the visible task
;                                        hands the screen to the
;                                        caller; refused for
;                                        nonexistent tasks, the
;                                        caller itself, and the last
;                                        remaining task)
;   POKE 23296,x: LET r = USR 1294    -> info query: x=1 who am I (the
;                                        calling task's id), x=2 who owns
;                                        the screen (visible id), x=3 a
;                                        16-bit mask of existing tasks,
;                                        x=4 mask of running (existing,
;                                        not paused), x=5 mask of paused,
;                                        x=6 mask of blocked (IPC wait)
;                                        (masks: bit n = task n)
;   POKE 23296,x: LET p = USR 1304    -> pause task x (x must exist,
;                                        not already be paused, and NOT
;                                        own the screen -- that refusal
;                                        prevents a user lockout)
;   POKE 23296,x: LET r = USR 1314    -> resume a paused task x
;   pause/resume return the affected task id; $FFxx = error, as above
;   IPC (proposal-task-ipc.md §4, 2026-11-18; 31KM roadmap 4l widened
;   the masks to 16 bits): any task may use any channel; mask bit n =
;   task n (0-15), a 16-bit LE value -- POKE 23298 = tasks 0-7,
;   POKE 23299 = tasks 8-15.  Blocking calls:
;   POKE 23296,c: POKE 23297,d: POKE 23298,m-lo: POKE 23299,m-hi:
;   LET r = USR 1324
;                                     -> publish data d to channel c with
;                                        pending mask m; blocks until all
;                                        addressed tasks have read (mask 0);
;                                        returns BC = c
;   POKE 23296,c: LET d = USR 1334    -> blocking read of channel c: waits
;                                        for own bit, returns data in BC,
;                                        clears the bit
;   errors do NOT stop the BASIC program (no ROM report is raised):
;   a failed call returns $FF00|code in BC (which prints as 65280+code in
;   BASIC; code also in the sticky k_lasterr, INFO x=7),
;   carry set + the code in A for machine-code callers
;   31KH roadmap 4g/4h keyword forms of the IPC pair (MOVE/VERIFY
;   retired): SEND <channel>,<value>,<mask> is the USR 1324 publish as
;   a statement (same cells, same silent fail); LET d = RECV <channel>
;   is the USR 1334 blocking read as an expression function (value =
;   the data byte, or $FF00|code on failure); both take full
;   expressions per stock POKE semantics
;   USR 1885  -> SOFT RESET (2026-11-29): kills EVERY task (including
;                                        the caller) and restarts task 0
;                                        as if from a fresh boot: TCBs
;                                        and IPC mailboxes wiped, page
;                                        pool re-seeded, task 0 reborn at
;                                        the ROM cold start, visible,
;                                        screen cleared.  Never returns;
;                                        no fn byte, no dispatcher.  Safe
;                                        from any task; typed as
;                                        RANDOMIZE USR 1885.
;   ERASE "<name>"                     -> erase a file from the SD card in
;                                        drive 1 (the save drive; drive 0
;                                        is never touched): a bare name
;                                        defaults to .TAP exactly like
;                                        SAVE/LOAD, an explicitly typed
;                                        extension stands; BC = 0 on
;                                        success, a silent $FF00|code
;                                        failure as above (6 = no such
;                                        file on the card)
; ---------------------------------------------------------------------------

        DEVICE ZXSPECTRUMNEXT

; ----- CPU speed (R44: bootstrap owns it; default = 28 MHz, R45) ----------
        IFNDEF NMT_CPU_SPEED
NMT_CPU_SPEED   = 3                 ; 0 = 3.5 MHz, 1 = 7, 2 = 14, 3 = 28
        ENDIF

; ----- build-time page configuration (spec §4.1) --------------------------
PAGE_ROM_LO     = 12                ; patched ROM image, lower half
PAGE_ROM_HI     = 13                ; patched ROM image, upper half
PAGE_DISPLAY    = 10                ; the page the ULA renders (visible slot 2)
PAGE_KERNEL     = 16                ; kernel code+data during tick/syscall
MAX_PAGE        = 96                ; usable pages 0-95 (stock 1 MB)

ENTRY_BANK      = 9                 ; NEX entry bank (mapped at $C000-$FFFF)
SCRATCH_SLOT    = 5                 ; kernel window slot ($A000-$BFFF)
COPY_SLOT       = 6                 ; second window used by the screen copy
SCRATCH_ADR     = $A000

; ----- task build constants (§6, §12) -------------------------------------
Task_CTX_SP     = $FF28             ; fabricated startup context top
TASK_CTX_LEN    = 24                ; bytes of the startup context block
TASK_ENTRY      = $0000             ; fresh interpreter: ROM cold start
PARAM_BLOCK     = $5B00             ; syscall parameter block (caller slot 2)
VIS_BYTE_OFF    = $1B10             ; $5B10 visibility byte within the page

; ----- ROM patch addresses (all in the always-mapped lower ROM half) -----
VECT_TICK       = $0038
VECT_NMI        = $0066
K_RESUME_ROM    = $04C2             ; dead tape block
K_SYSRET_ROM    = $04EA             ; right after k_resume
STUB_CREATE     = $04F0
STUB_SWITCH     = $04FA
STUB_KILL       = $0504             ; USR 1284 (fn 4)
STUB_INFO       = $050E             ; USR 1294 (fn 5)
STUB_PAUSE      = $0518             ; USR 1304 (fn 7)
STUB_RESUME     = $0522             ; USR 1314 (fn 8)
STUB_PUBLISH    = $052C             ; USR 1324 (fn 9)
STUB_READ       = $0536             ; USR 1334 (fn 10)
STUB_SPAWN      = $0540             ; USR 1344 (fn 11, load/save proposal)
STUB_LOAD       = $054A             ; USR 1354 (fn 13). 31CO removed it
                                    ; (far mode uncured); 31DH reinstates:
                                    ; the 31CW foff carry fix cured the load
                                    ; engine, MTTEST needs the syscall
STUB_SAVE       = $0554             ; USR 1364 (fn 12, phase 2)
STUB_RESET      = $075D             ; USR 1885 (no fn: one-way soft reset)
LD_TRAMP_ROM    = $0560             ; LOAD/SAVE keyword trampoline (dead block)
SV_CHK_ROM      = $0856             ; 3a: the SAVE/LOAD keyword return check
                                     ; (the retired 31EO latch band)
SC_TASK_ROM     = $085E             ; 4c: sc_task, the $D3 value-returning
                                     ; function (roadmap 4c) -- after sv_chk
SC_LOOP_ROM     = $386E             ; 31KH: sc_loop, the S-LOOP-1 walk relay,
                                     ; RELOCATED from $07A3 to the stock
                                     ; ROM's own dead filler $386E-$3CFF
                                     ; (1170 pure-$FF bytes, byte-verified:
                                     ; live code ends at $386D with a RET).
                                     ; The 31JV home had 13 bytes; the 4h
                                     ; $D6 divert grew it to 16, the 10c
                                     ; $D5 divert to 21, and the $2500
                                     ; JP reaches anywhere, so the whole
                                     ; relay moved.  Task context maps
                                     ; slot 1 = ROM high -- the same
                                     ; mapping the stock walk at $2503
                                     ; proves on every expression.  The
                                     ; old gap $07A3-$07B5 reverts to dead
                                     ; stock tape bytes (k_mkroom's RET at
                                     ; $07A2 and k_wpcl at $07B6 untouched).
SC_RECV_ROM     = $3883             ; 31KH 4h: sc_recv, the $D6 RECV
                                     ; value-returning function (roadmap
                                     ; 4h), right behind the relay (+5:
                                     ; the 10c $D5 divert grew sc_loop)
        IFDEF NMT_IPCPROBE
        ; 31KJ: the IPC-probe beacons grow sc_recv past $38AC, so
        ; send_stub moves into the filler for the PROBE build only
SEND_STUB_ROM   = $38E0
        ELSE
SEND_STUB_ROM   = $38AC             ; 31KH 4g: send_stub, the SEND
                                     ; statement front (MOVE retired)
        ENDIF
EXPAND_WRAP_ROM = $3920             ; 8c: EXPAND-ONE scroll wrapper, ROM
                                     ; half (see expand_wrap below; the
                                     ; kernel half pairs at the SAME
                                     ; address in page 16)
KERNEL_WRAP_OFF = $3925             ; 8c: the wrapper's kernel half, in
                                     ; the page-16 window (free: kernel
                                     ; data ends at offset $1756)
SC_KINFO_ROM    = $392E             ; 10c: sc_kinfo, the $D5 K_INFO
                                     ; value-returning function (MERGE
                                     ; retired), in the dead filler after
                                     ; the 8c wrapper's ROM halves and
                                     ; below the $39E0 spray strip
CAT_CHUNK_ROM   = $3956             ; 6a: cat_chunk, the shared CAT/TASK_L
                                     ; chunk printer (B = stride), in the
                                     ; same filler, still below the strip
STUB_CAT        = $05C5             ; USR 1477 (fn 14, CAT_TAP)
CAT_TRAMP_ROM   = $05CF             ; CAT keyword trampoline + print phase
P_CAT_ROM       = $1B14             ; P-CAT entry (class $00 + DEFW, addr patched)
P_ERASE_ROM     = $1B10             ; P-ERASE entry (class $0A + $00 + DEFW, the
                                   ; DEFW -> erase_stub, 31HT)
ERASE_STUB_ROM  = $07D0             ; ERASE keyword stub (STK-FETCH + handoff)
P_SEND_ROM      = $1B0A             ; 31KH 4g: P-MOVE entry (stock [0A][2C][0A]
                                   ; [00][DEFW $1793], 6 bytes) -> P-SEND
                                   ; ([08][2C][06][00][DEFW send_stub] --
                                   ; class-08 parses ch,val, [2C] eats the
                                   ; comma, class-06 parses the mask; an
                                   ; EXACT 6-byte fit, no offsets-table
                                   ; patch needed).  MOVE retired.
P_RECV_ROM      = $1AE1             ; 31KH 4h: P-VERIFY entry -- deliberately
                                   ; UNPATCHED: RECV is an expression
                                   ; function (sc_recv via the $2500
                                   ; relay), and the statement position of
                                   ; $D6 keeps the stock VERIFY machinery,
                                   ; the 4c TASK_N precedent.  The class-0B
                                   ; byte at $1AE1 is also MERGE's chain
                                   ; head region ($1AE2) and BEEP's entry
                                   ; ($1AE3-$1AE6) -- all three stay stock
                                   ; (see the P-RECV note at the entry).
                                   ; 10c: the same precedent for $D5 --
                                   ; K_INFO gains the expression path via
                                   ; the relay (cp $D5 -> sc_kinfo), the
                                   ; statement position keeps the stock
                                   ; MERGE machinery (its REPORT-C), only
                                   ; the token display text changed.
P_CLOSE_ROM     = $1B02             ; 4d: P-CLOSE entry (stock $06+$00+DEFW;
                                   ; -> $08+$00+DEFW taskc_stub, 31KA)
P_FORMAT_ROM    = $1B06             ; 4e: P-FORMAT entry (stock $0A+$00+DEFW
                                   ; CAT-ETC; -> $00+DEFW stub_reset, 31KC)
P_LLIST_ROM     = $1ADC             ; 4f: P-LLIST entry (stock $05+DEFW
                                   ; $17F5; -> $00+DEFW taskl_stub, 31KE)
TASKL_STUB_ROM  = $07DC             ; 4f: the TASK_L keyword front (the
                                   ; retired k_slotwit band after erase_stub)
CAT_LOOP_ROM    = $05D8             ; 4f: cat_tramp's .loop (the shared
                                   ; chunk-print entry; .cont at $05E7)
TASKC_STUB_ROM  = $08A4             ; 4d: TASK_C keyword front (sc_task band tail)
TASKC_TAIL_ROM  = $006A             ; 4d: the bank-swap tail (dead NMI block)
TWO_PARAM_ROM   = $1E85             ; stock TWO-PARAM: state -> A, id -> BC
STK_TO_A_ROM    = $2314             ; 31KH: stock STK-TO-A: pops the calc
                                   ; stack's top value into A (FP-TO-A
                                   ; low byte; >16-bit or negative raises
                                   ; REPORT-B at $24F9, 256-65535 keeps
                                   ; the low byte exactly like POKE's
                                   ; value path) -- used 3x by send_stub
                                   ; (mask, value, channel) and once by
                                   ; sc_recv (the channel operand)
STK_FETCH_ROM   = $2BF1             ; STK-FETCH: BC = len, DE = string body
DRV_PARSE_ROM   = $0811             ; 31HU: STK-FETCH + mandatory d: prefix eat
CAT_NUM_ROM     = $082E             ; 31HU: CAT's SAVE-ETC operand interceptor
FETCH_NUM_ROM   = $1CDE             ; FETCH-NUM: CR/':' -> zero, else EXPT-1NUM
CLASS_0A_ROM    = $1C8C             ; CLASS-0A/EXPT-EXP (SAVE-ETC stock operand)
SYNTAX_Z_ROM    = $2530             ; SYNTAX-Z: Z = syntax-check pass
SCANNING_ROM    = $24FB             ; 4c: SCANNING, the expression scanner
STACK_BC_ROM    = $2D2B             ; 4c: STACK-BC, BC -> calculator stack
S_NUMERIC_ROM   = $26C3             ; 4c: S-NUMERIC: SET 6,FLAGS + S-CONT-1
S_CONT_2_ROM    = $2712             ; 4c: S-CONT-2: the scanner continuation
S_LOOP1_WALK    = $2500             ; 4c: S-LOOP-1's LD HL,$2596 -> JP relay
TOKEN_OPEN_ROM  = $0131             ; 4c: the $D3 display entry (stock OPEN #)
FP_TO_BC_ROM    = $2DA2             ; FP-TO-BC: pops the calc stack into BC
CL_ALL_ROM      = $0DAF             ; CL-ALL (clear + open S + pos 0,0; unlike
                                   ; the CLS command it does NOT fall into
                                   ; CLS-LOWER afterwards, which would leave
                                   ; TV_FLAG bit0 set = "lower screen in
                                   ; use" and print into the editor's two
                                   ; bottom lines -- the vanished CAT)

; ----- syscall function numbers (§12) -------------------------------------
FN_TASK_CREATE          = 1
FN_TASK_SWITCH_VISIBLE  = 2
FN_TASK_KILL            = 4             ; USR 1284
FN_TASK_INFO            = 5             ; USR 1294
FN_TASK_PAUSE           = 7             ; USR 1304
FN_TASK_RESUME          = 8             ; USR 1314
FN_IPC_PUBLISH          = 9             ; USR 1324
FN_IPC_READ             = 10            ; USR 1334
FN_SPAWN_RUN            = 11            ; USR 1344 (fn 11 per proposal)
FN_SAVE_BAS             = 12            ; USR 1364 (phase 2)
FN_LOAD_BAS             = 13            ; USR 1354 (fn 8 taken by RESUME)
FN_CAT_TAP              = 14            ; USR 1477: first 16 entries,
                                     ; 14-byte stride, into $5B00
FN_CAT_LIST             = 15            ; CAT keyword: full listing in
                                     ; 16-entry chunks (trampoline only,
                                     ; no USR stub; fn number free)
FN_ERASE                = 16            ; ERASE keyword (31HT)
FN_TASK_CONTROL         = 17            ; 4d: TASK_C keyword (CLOSE # retired);
                                     ; id at PB_TARGET, state at PB_TCTL,
                                     ; routed by k_sys_taskctl to kill/
                                     ; pause/resume/switch (the USR
                                     ; 1284/1304/1314/1274 semantics
                                     ; unchanged)

; ----- ROM addresses used by the load/save layer --------------------------
SA_ALL_ROM      = $075A             ; SAVE-ETC's SA-ALL: patched with JP tramp
STMT_RET_ROM    = $1B76             ; STMT-RET (trampoline RET target; the main
                                    ; loop pushes $1B76 as the statement return
                                    ; address -- $1B9A is mid-instruction and
                                    ; landing there raised REPORT-N)
REPORT_C_ROM    = $1C8A             ; Nonsense in BASIC (unsupported forms)
T_ADDR          = $5C74             ; command id inside SAVE-ETC (0..3)
VARS_SV         = $5C4B
PROG_SV         = $5C53
ELINE_SV        = $5C59
KCUR_SV         = $5C5B             ; editor cursor (where the next typed
                                    ; key inserts)
LASTK_SV        = $5C08             ; last key (the ROM keyboard scan's
                                    ; pending-key byte with FLAGS2 bit 5)
NXTLIN_SV       = $5C55             ; next line to be run (set by LINE-RUN)
OLDPPC_SV       = $5C57             ; OLDPPC, the previous line number
STKEND_SV       = $5C65
STKBOT_SV       = $5C63             ; calculator-stack bottom
WORKSP_SV       = $5C61             ; end of the growing edit line
XPTR_SV         = $5C5F             ; X_PTR, the ROM's temporary pointer
NEWPPC_SV       = $5C42
NSPPC_SV        = $5C44
ERRNR_SV        = $5C3A
ERRSP_SV        = $5C3D
FLAGS_SV        = $5C3B
CH_ADD_SV       = $5C5D             ; the fetch pointer of the statement
                                    ; loop (RST 18 reads/writes it - - 7 ld
                                    ; hl,(nn) + 15 ld (nn),hl in the ROM).
                                    ; $5C5F is X_PTR, the last-error-position
                                    ; marker (0224's fix pointed this one by
                                    ; mistake and left CH_ADD on the
                                    ; destroyed command line)

; ----- load/save param block layout ($5B00.., caller's slot-2 page) -------
PB_TARGET       = $5B00             ; target task id ($FF = caller)
PB_TYPE         = $5B01             ; 0=BASIC 1=CODE 2=DATA-num 3=DATA-char
PB_IPCD         = $5B01             ; 31KH: same cell as PB_TYPE, the IPC
                                    ; publish data byte ($5B01 = d, read by
                                    ; k_sys_publish; the cell is copied into
                                    ; kernel RAM at syscall entry, so the
                                    ; sharing with the SAVE/LOAD engine is
                                    ; time-separated and safe)
PB_START        = $5B02             ; CODE start, 16-bit LE
PB_IPCM         = $5B02             ; 31KH: same cell as PB_START, the IPC
                                    ; publish mask (31KM 4l: 16-bit LE --
                                    ; $5B02 = tasks 0-7, $5B03 = tasks 8-15;
                                    ; the cell is copied into kernel RAM at
                                    ; syscall entry and the hi byte is then
                                    ; zeroed, so a stale PB_START hi from a
                                    ; load/save can never leak into the next
                                    ; old-style USR publish)
PB_IPCH         = $5B03             ; 31KM 4l: mask hi (same cell as
                                    ; PB_START+1 -- time-separated, safe)
PB_LEN          = $5B04             ; CODE length, 16-bit LE
PB_NAMESRC      = $5B1F             ; 0 = filename in f$, 1 = inline at PB_NAME
PB_NAME         = $5B20             ; 11-byte 8.3 name when PB_NAMESRC=1
PB_DRIVE        = $5B06             ; 31HU: drive digit 0/1 from the `d:` prefix
PB_SPSRC        = $5B07             ; 4c: 0 = spawn name from f$ (USR 1344),
                                    ; 2 = name at the pointer below (sc_task);
                                    ; written by sc_task immediately before
                                    ; the dispatch, consumed-and-cleared by
                                    ; k_sys_spawn at entry on BOTH paths, so
                                    ; no stale value can survive the call
PB_SPBODY       = $5B08             ; 4c: spawn name body pointer (16-bit)
PB_SPLEN        = $5B0A             ; 4c: spawn name length (16-bit)
PB_TCTL         = $5B0C             ; 4d: TASK_C state operand (1=end 2=pause
                                    ; 3=resume; staged by taskc_stub, read by
                                    ; k_sys_taskctl; $5B0C-$5B0F otherwise
                                    ; unused -- $5B10 is the visibility byte)
PB_ANAME        = $5B2B             ; 1e phase C: DATA array name letter (descriptor param1 hi)
; 31JZ: the 31JW/31JX hunt witnesses ($5B2C/$5B2D/$5B2E, $5B34/$5B35,
; $5B60-$5B65, $5B80-$5B8F) and all their writers are RETIRED -- the hunt
; closed at 31JY: the 31EN resume latch was overwriting sc_task's
; `ld a,2` immediate and `ld (PB_SPSRC),a` opcode at $088A/$088B on every
; resume (the cells moved to the dead k_errw filler $000B-$000E; see
; k_resume).  121229: byte-exact staging, r=1, mask=3, mttest all-pass.

CAT_DRV         = $5BE3             ; 31HU: CAT keyword drive operand (plate cell)

; ----- load/save error codes (R31) ----------------------------------------
ERR_IO          = 5                 ; SD/SPI/FAT failure or timeout
ERR_NOFILE      = 6                 ; file not found on card
ERR_BADNAME     = 7                 ; missing/invalid f$ or filename
ERR_NODRIVE     = 8                 ; 31HU: missing/invalid d: drive prefix

; ----- TCB layout (spec §6.2: 48 B/task, KTCB + id*48) --------------------
TCB_SIZE        = 48
TCB_PC          = 0
TCB_SP          = 2
TCB_REGS        = 4
TCB_I           = 20
TCB_STATE       = 22
TCB_FLAGS       = 23                ; bit 0 = visible; bit 1 = 31HU: spawn drive
TCB_PAGES       = 24                ; 8 B: slots 2-7 pages (+2 pad bytes)
TCB_PRIVPG      = 32                ; task's own slot-2 page
TCB_IPCC        = 34                ; IPC block: channel being waited on
TCB_IPCK        = 35                ; IPC block: kind (1=publish, 2=read)
TCB_LDNAME      = 36                ; SPAWN_RUN: 11-byte 8.3 filename (spare)
TCB_LDAUTO      = 47                ; SPAWN_RUN: autorun-pending flag

STATE_FREE      = 0
STATE_READY     = 1
STATE_PAUSED    = 3                 ; spec §6.2 numbering (2 = running,
                                     ; never stored: k_cur tracks it)
STATE_BLOCKED   = 5                 ; spec §6.2 blocked slot; wake condition
                                     ; in TCB_IPCC/TCB_IPCK (IPC) -- the
                                     ; input-block variant is not built

; ----- syscall error codes (R31) ------------------------------------------
ERR_NOSYS       = 1                 ; unknown function
ERR_BADID       = 2                 ; id out of range 0-15
ERR_BADST       = 3                 ; target in no state to accept
ERR_NORES       = 4                 ; no free TCB or no free pages

; ===========================================================================
; Part 1 -- ROM image (UNMODIFIED file + build-time patches -> pages 12+13)
; ===========================================================================
        MMU 0 1, PAGE_ROM_LO, $0000
rom48k          INCBIN "rom/48.rom"
        ASSERT $ == $4000           ; exactly 16 KiB placed
        ASSERT {b $0000} == $F3     ; START begins with DI
        ASSERT {b $0038} == $F5     ; original MASK-INT begins PUSH AF
        ASSERT {b $0C0A} == $E5     ; PO-MSG begins PUSH HL

; R73 boot banner (M0/M1 keep fixed 2026; M4/M5 show the v1 version
; zone: "V1" + a 2-char base-36 build id from build.sh -- NMT_BD1/NMT_BD0,
; "00" = the v1 release itself, 01..0Z,10..ZZ for later builds)
; TRACE builds (NMT_TRACE, out/nextmt_m5.nex) show their own text so the
; variant is recognisable on screen; 28-byte layout identical to M4
        ORG $1539
banner: DB $7F
        DB "V1", NMT_BD1, NMT_BD0
        IFDEF NMT_TRACE
        DB " NEXTMT TRACE ROM    O"
        ELSE
        DB " NEXTMT MULTITASKING O"
        ENDIF
        DB $D3                      ; S+$80 terminator
        ASSERT $ == $1555
        ASSERT {b $1538} == $A0     ; message-0 step-over byte untouched
        ASSERT {b $1555} == $3E     ; REPORT-G intact (LD A,$10)

; 31HA phase 1 / 31HU phase 8: error message $17 ('O', stock "Invalid
; stream" -- raised by the stock CAT-ETC stub family: CAT/ERASE/FORMAT/
; MOVE without the Interface 1, and by bad stream numbers) is
; repurposed as the phase-8 drive-prefix refusal report.  The message
; entry keeps its stock 14-byte footprint ("Drive# needed", pmark's
; 31HV wording; PO-MSG suppresses trailing spaces, so the report line
; reads "O Drive# needed"): the messages after it, ", " at $1537 and
; the banner at $1539 are addressed absolutely by the ROM and cannot
; shift, and PO-SEARCH walks the table by counting bit7-terminated
; entries -- one terminator at the end keeps the walk intact.  Caveat:
; stock bad-stream errors now also read "Drive# needed" -- the price of
; the reuse.
        ORG $14FA
ermsg_o: DB "Drive# needed"         ; 13 chars
        DB ' '+$80                   ; terminator: last byte bit7-set
        ASSERT $ == $1508
        ASSERT {b $1508} == 'F'      ; "FN without DEF" (message P) intact
        ASSERT {b $1507} == $A0     ; terminator: ' ' + $80

; 31JR roadmap 3a: error message $1A (report R, stock "Tape loading
; error" -- raised only by the stock tape load path, dead on this
; system: SA-ALL traps every LOAD to ld_tramp and the LD-BYTES pilot
; machinery is repurposed, so no stock path can ever raise $1A) is
; repurposed as the FAILED SAVE report.  sv_chk raises it whenever a
; keyword SAVE comes back from the kernel with carry set, so the user
; always sees "R Save error" instead of a silent pass.  The message
; keeps its stock 18-byte footprint ($1525-$1536): PO-SEARCH walks the
; table by counting bit7-terminated entries, so the pad spaces and
; the single terminator at $1536 keep the walk and the absolutely-
; addressed ", " ($1537) + banner ($1539) after it intact; PO-MSG
; suppresses trailing spaces, so the report line reads "R Save error".
        ORG $1525
ermsg_r: DB "Save error"            ; 10 chars, $1525-$152E
        DS 7, ' '                   ; pad to the stock footprint
        DB ' '+$80                  ; terminator at $1536
        ASSERT $ == $1537
        ASSERT {b $1537} == ','     ; ", " step-over intact
        ASSERT {b $1538} == $A0

; 31KA roadmap 4d: the token display table RE-EMITTED whole.  Stock
; $0095-$0204, 92 bit7-terminated entries; PO-SEARCH ($0C44) walks it by
; COUNTING entries against the token number (no terminator byte), so
; the entry COUNT and ORDER must be preserved -- a mid-table length
; change only shifts the later entries, and any net shrink leaves dead
; bytes before MAIN-KEYS that the count-driven walk never reads.
; 31JS's 4c swap rides along in the re-emit (the $D3 entry OPEN # ->
; TASK_N, 6 B for 6 B), and 4d renames the $D4 entry CLOSE # (7 B) ->
; TASK_C (6 B): the -1 shrink moves every later entry down one byte.
; 31KC roadmap 4e renames the $D0 entry FORMAT (6 B) -> REBOOT (6 B):
; an EXACT in-place swap, nothing moves.  31KE roadmap 4f renames the
; $E1 entry LLIST (5 B) -> TASK_L (6 B): the +1 growth consumes the
; dead byte at $0204 (the stock final terminator, never walked -- the
; 4d shrink left it) and the blob ends flush at MAIN-KEYS.
; 31KH roadmap 4g/4h renames the $D1 entry MOVE (4 B) -> SEND (4 B, an
; EXACT in-place swap) and the $D6 entry VERIFY (6 B) -> RECV (4 B):
; the -2 shrink ends the walk at $0202 and leaves $0203-$0204 as dead
; pad (the count-driven walk stops at COPY, $FE -- the same
; never-walked verdict as the stock final byte), so the re-emit pads
; with $FF,$FF to keep the flush at MAIN-KEYS.
; 10c renames the $D5 entry MERGE (5 B) -> K_INFO (6 B: the terminator
; bit rides the final 'O', $CF): the +1 growth consumes exactly one of
; the two $FF pad bytes, so the blob ends flush at $0205 with a single
; dead pad byte.  K_INFO is letter-initial (a
; function spelling, no leading space); PO-EACH's letter-initial
; command-token rule prints it with a leading space in listings, the
; same cosmetics as TASK_N/TASK_C/TASK_L.
; PO-TOKENS' LD DE,$0095 and the KEY-SCAN tables at $0205
; stay absolutely addressed and untouched.  Typing still emits
; $D3/$D4/$E1/$D5 from the stock E-mode keys; the text is pure
; cosmetics for LIST.  PO-EACH prints letter-initial command tokens
; with a leading space, so LIST shows ` TASK_N"..."` / ` TASK_C 1,2` /
; ` TASK_L`.
        ORG $0095
token_tbl:
        db $BF, $52, $4E, $C4, $49, $4E, $4B, $45, $59, $A4, $50, $C9, $46, $CE
        db $50, $4F, $49, $4E, $D4, $53, $43, $52, $45, $45, $4E, $A4, $41, $54
        db $54, $D2, $41, $D4, $54, $41, $C2, $56, $41, $4C, $A4, $43, $4F, $44
        db $C5, $56, $41, $CC, $4C, $45, $CE, $53, $49, $CE, $43, $4F, $D3, $54
        db $41, $CE, $41, $53, $CE, $41, $43, $D3, $41, $54, $CE, $4C, $CE, $45
        db $58, $D0, $49, $4E, $D4, $53, $51, $D2, $53, $47, $CE, $41, $42, $D3
        db $50, $45, $45, $CB, $49, $CE, $55, $53, $D2, $53, $54, $52, $A4, $43
        db $48, $52, $A4, $4E, $4F, $D4, $42, $49, $CE, $4F, $D2, $41, $4E, $C4
        db $3C, $BD, $3E, $BD, $3C, $BE, $4C, $49, $4E, $C5, $54, $48, $45, $CE
        db $54, $CF, $53, $54, $45, $D0, $44, $45, $46, $20, $46, $CE, $43, $41
        db $D4, $52, $45, $42, $4F, $4F, $D4, $53, $45, $4E, $C4, $45, $52, $41
        db $53, $C5, $54, $41, $53, $4B, $5F, $CE, $54, $41, $53, $4B, $5F, $C3
        db $4B, $5F, $49, $4E, $46, $CF, $52, $45, $43, $D6, $42, $45, $45
        db $D0, $43, $49, $52, $43, $4C, $C5, $49, $4E, $CB, $50, $41, $50, $45
        db $D2, $46, $4C, $41, $53, $C8, $42, $52, $49, $47, $48, $D4, $49, $4E
        db $56, $45, $52, $53, $C5, $4F, $56, $45, $D2, $4F, $55, $D4, $4C, $50
        db $52, $49, $4E, $D4, $54, $41, $53, $4B, $5F, $CC, $53, $54, $4F, $D0, $52
        db $45, $41, $C4, $44, $41, $54, $C1, $52, $45, $53, $54, $4F, $52, $C5
        db $4E, $45, $D7, $42, $4F, $52, $44, $45, $D2, $43, $4F, $4E, $54, $49
        db $4E, $55, $C5, $44, $49, $CD, $52, $45, $CD, $46, $4F, $D2, $47, $4F
        db $20, $54, $CF, $47, $4F, $20, $53, $55, $C2, $49, $4E, $50, $55, $D4
        db $4C, $4F, $41, $C4, $4C, $49, $53, $D4, $4C, $45, $D4, $50, $41, $55
        db $53, $C5, $4E, $45, $58, $D4, $50, $4F, $4B, $C5, $50, $52, $49, $4E
        db $D4, $50, $4C, $4F, $D4, $52, $55, $CE, $53, $41, $56, $C5, $52, $41
        db $4E, $44, $4F, $4D, $49, $5A, $C5, $49, $C6, $43, $4C, $D3, $44, $52
        db $41, $D7, $43, $4C, $45, $41, $D2, $52, $45, $54, $55, $52, $CE, $43
        db $4F, $50, $D9
        db $FF                       ; 10c fix: MERGE(5B)->K_INFO(6B, the
                                    ; terminator rides the final 'O' as
                                    ; $CF -- the first cut typed a plain
                                    ; $4F before it and LIST showed
                                    ; "K_INFOO") leaves 1 pad byte;
                                    ; PO-SEARCH counts entries, never
                                    ; reads it -- blob still flush at
                                    ; MAIN-KEYS
        ASSERT $ == $0205            ; 10c: MERGE(5B)->K_INFO(6B) consumed
                                    ; 1 of the 31KH shrink pad's 2 bytes
        ASSERT {b $0130} == $C5      ; ERASE's terminator ('E'+$80) before TASK_N
        ASSERT {b $0205} == $42      ; MAIN-KEYS' first stock byte untouched

; Tick entry stub at $0038 (as M1, R3 <= 32 bytes, R15/R2/R5/R53 context).
; 31GB: the slot-1 bank to the kernel moved OUT of the stub into k_wpcl
; ($07B6) -- the wild-park PC latch there must run while slot 1 still
; holds the interrupted task's live mapping (the just-pushed frame's
; [SP+22] return word is only readable through it), so the stub now
; tail-jumps through the helper; k_wpcl does the NEXTREG and the JP.
; ---------------------------------------------------------------------------
        ORG VECT_TICK
tick_stub:
        push af                     ; task AF
        push bc
        push de
        push hl
        ex af,af'                    ; task A'F'
        push af
        ex af,af'
        exx                          ; task B'C'D'E'H'L'
        push bc
        push de
        push hl
        exx
        push ix
        push iy
        ld a,i                       ; A = task I (tick path: IFF1 was 1)
        push af
        jp k_wpcl                    ; 31GB: latch + bank + jp k_tick
        ASSERT $ == $004E
        ASSERT $ - tick_stub == 22

; ---------------------------------------------------------------------------
; NMI entry at $0066 (R46 exit: hard-reset the machine into NextZXOS).
; NextReg $02 bit 1 is the core's hardware-reset request: it reboots and
; restores the default MMU/speed without any self-unmapping here.
; The patch is ONLY 4 bytes ($0066-$0069): original LATER-CH+1 begins at
; $0074 and MUST stay intact -- clobbering its first byte (`LD HL,($5C5D)`)
; breaks NEXT-CHAR and kills every ENTER keypress.
; ---------------------------------------------------------------------------
        ORG VECT_NMI
nmi_stub:
        nextreg $02, $02              ; register $02, bit 1 = hard reset
        ASSERT $ <= $0073
        ASSERT {b $0074} == $2A       ; LATER-CH+1: LD HL,($5C5D)

; 31KA roadmap 4d: taskc_tail -- the TASK_C bank-swap tail (9 bytes in
; the dead stock NMI continuation $006A-$0073; scanrefs zero references
; into $0066-$0073, the stock JR to $0070 inside the block died with
; nmi_stub's 4-byte patch). Same shape as every USR stub: DI closes the
; EI window, the caller's AF is hoarded for the dispatcher's exit, and
; slot 1 swaps to the kernel before the jump. Reached only via
; taskc_stub's jp (registers already staged); the KERNEL function
; number is in A on entry.
        ORG TASKC_TAIL_ROM
taskc_tail:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_dispatcher             ; A = fn (R31: A is dead after this)
        ASSERT $ <= $0073           ; LATER-CH+1 at $0074 untouched

; ---------------------------------------------------------------------------
; Resume stub at $04C2 (as M1; dead tape block; 40 bytes)
; ---------------------------------------------------------------------------
        ORG K_RESUME_ROM
k_resume:
        nextreg $51, PAGE_ROM_HI     ; kernel out, ROM high in (executed from
                                     ; slot 0, never slot 1: R17/R55)
        ; The old /INT-release poll (NextReg $22 bit 7) is REMOVED
        ; (see the history below). The 14 filler bytes are now the
        ; 31EN RESUME LATCH: the landing PC of every resume.  The
        ; parked frames' return word sits at SP+22/23 (the same word
        ; the 31DJ/31EL frame checks read) -- a legitimate blocked
        ; task lands at $2D2B; anything else = a wrong landing, the
        ; mid-ROM re-entry that drives the wild print loop (041857:
        ; the wild raise ran with slot 2 = page 0A, the visible plate).
        ; 31JY: the latch cells moved $088A/$088B -> $000B/$000C (the
        ; dead k_errw filler, same always-mapped slot-0 page).  The old
        ; cells sat inside 31JS sc_task's band: every resume overwrote
        ; sc_task's `ld a,2` immediate and `ld (PB_SPSRC),a` opcode
        ; ($088A/$088B), so the SPSRC store never survived and every
        ; TASK_N flight staged SPSRC=0 (121221: band0 already mutated
        ; right after LOAD; pre/post dumps show exactly those two
        ; bytes cycling through landing PCs $3396/$339C/$0BE4).
        ; Byte budget: exactly the old 14-byte filler.
        ld hl,22                    ; 3
        add hl,sp                   ; 1
        ld a,(hl)                   ; 1
        ld ($000B),a                ; 3
        inc hl                      ; 1
        ld a,(hl)                   ; 1
        ld ($000C),a                ; 3
        nop                         ; 1 (pad: 14 = the old filler)
        pop af                        ; A = saved I
        ld i,a
        pop iy
        pop ix
        exx
        pop hl                       ; task H'L'
        pop de                       ; task D'E'
        pop bc                       ; task B'C'
        exx
        ex af,af'
        pop af                       ; task A'F'
        ex af,af'
        pop hl                       ; task HL
        pop de
        pop bc
        pop af                       ; task AF
        ei
        reti
        ASSERT $ == K_SYSRET_ROM

; ---------------------------------------------------------------------------
; Syscall return stub at $04EA (NEW, 6 bytes): the tail of every syscall.
; The maintenance of slot 1 back to the ROM's upper half MUST happen from
; slot-0 code -- after this NEXTREG the kernel page is gone and the next
; fetch would come from unmapped memory (R17/R55).  NEXTREG / EI / RET
; leave flags untouched, so the dispatcher's carry result survives.
; ---------------------------------------------------------------------------
        ORG K_SYSRET_ROM
k_sysret:
        nextreg $51, PAGE_ROM_HI
        ei
        ret
        ASSERT $ == STUB_CREATE

; ---------------------------------------------------------------------------
; USR syscall stubs (NEW, §12/R34).  9 code bytes + 1 pad = the published
; 10-byte slot each; the addresses $04F0/$04FA are the API (USR 1264/1274):
;   DI        -- (hardening 2026-11-14, trap evidence 202611140932) close
;                the stub's EI window: a tick landing between the NEXTREG
;                and the dispatcher's DI was resumed by k_restore's
;                unconditional $51=13 and continued executing at kernel
;                addresses through ROM bytes -- the half-frame collision
;                behind the typed-create derail (run with SP=$FF32 mid
;                syscall frame, pushed IY=$5C3A, ring PC through $0044 =
;                mid tick stub).  DI moves the whole bank swap under
;                interrupt protection.
;   PUSH AF   -- hoards the caller's AF on the machine stack; the
;                dispatcher never saves AF, so its exit pops this frame
;                as the caller's AF (R2/R53)
;   NEXTREG $51,kernel -- bank the kernel into slot 1
;   JP k_disp_*  -- into the per-function kernel entry; the LD A,fn byte
;                moved to kernel space to pay for the DI byte
; Entered via USR by: PUSH BC / RET in usr-no -- the top of the machine
; stack already holds STACK-BC ($2D2B); the stub-preserving style means the
; final RET in k_sysret lands exactly where the plain ROM contract expects.
; ---------------------------------------------------------------------------
        ORG STUB_CREATE
stub_create:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_create
        nop                           ; pad to the published 10-byte slot
        ASSERT $ == STUB_SWITCH

        ORG STUB_SWITCH
stub_switch:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_switch
        nop                           ; pad to the published 10-byte slot
        ASSERT $ == STUB_KILL

        ORG STUB_KILL
stub_kill:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_kill
        nop
        ASSERT $ == STUB_INFO

        ORG STUB_INFO
stub_info:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_info
        nop
        ASSERT $ - stub_info == 10
        ASSERT $ == STUB_PAUSE

        ORG STUB_PAUSE
stub_pause:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_pause
        nop
        ASSERT $ - stub_pause == 10
        ASSERT $ == STUB_RESUME

        ORG STUB_RESUME
stub_resume:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_resume
        nop
        ASSERT $ - stub_resume == 10
        ASSERT $ == STUB_PUBLISH

        ORG STUB_PUBLISH
stub_publish:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_publish
        nop
        ASSERT $ - stub_publish == 10
        ASSERT $ == STUB_READ

        ORG STUB_READ
stub_read:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_read
        nop
        ASSERT $ - stub_read == 10
        ASSERT $ == STUB_SPAWN

        ORG STUB_SPAWN
stub_spawn:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_spawn
        nop
        ASSERT $ - stub_spawn == 10
        ASSERT $ == STUB_LOAD

        ORG STUB_LOAD
stub_load:
        ; 31DH: reinstated (31CO had `ld bc,$FF01; ret` here). The 31CO
        ; verdict killed the BASIC API because a load targeting ANOTHER
        ; task (PB_TARGET != caller) died at stage 14, sector 1 cycling
        ; -- callee entries near a fresh 512-crossing were silently
        ; vetoed (221648/221657/221704: e=0, o=449; the sole entering
        ; refill came ~5655 crossing-only iterations in, 221610+). The
        ; hunt continued anyway and 31CW found the real defect: the
        ; FAT32 foff carry loss -- (clu&127)*4 dropped the carry in A,
        ; so every cluster with (clu&127)>=64 read its chain entry at a
        ; wrong offset (BIGFIL 48120: 480 -> 224), corrupting the load
        ; data itself; CELLSO 291744 then completed the full engine on
        ; hardware (stage 15, residue 0). With the engine cured the
        ; syscall returns: USR 1354 with PB_TARGET = the caller or
        ; another task, name from f$ (PB_NAMESRC=0) or inline.
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_load
        nop
        ASSERT $ - stub_load == 10
        ASSERT $ == STUB_SAVE

        ORG STUB_SAVE
stub_save:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_save
        nop
        ASSERT $ - stub_save == 10
        ASSERT $ <= LD_TRAMP_ROM

; ---------------------------------------------------------------------------
; LOAD/SAVE keyword trampoline (proposal-load-save.md §3.1).  SA-ALL at
; $075A is patched with "JP LD_TRAMP_ROM", so all four tape commands
; (SAVE/LOAD/VERIFY/MERGE, T_ADDR $5C74 = 0..3) land here.  LOAD builds the
; param block from the ROM's own descriptor (IX: type +0, name +1..+10,
; len +11/12, param1 +13/14, param2 +15/16) and calls the kernel LOAD_BAS;
; the kernel return word is STMT-RET so k_sysret's RET lands in the
; statement loop, where a set NEWPPC auto-runs the program (stock
; behaviour).  VERIFY/MERGE and the DATA types raise REPORT-C (R66).
; 1e phase A: SAVE passes types 0 (BASIC) and 3 (CODE) through the
; shared type gate below; the CODE start/len ride in the descriptor
; (stock SA-CODE fills +$0B..+$0E, SCREEN$ = $4000/$1B00).
; 1e phase C: the DATA types (1 numeric array, 2 char array) pass too.
; The stock trap leaves HL = the array DATA pointer (0 for a LOAD of a
; not-yet-existing array) and the descriptor carries datalen at +11/12
; and the array name letter at param1 hi (+14) -- exactly what the
; engine needs.  PB_TYPE = 2 (numeric) / 3 (char), PB_START = HL.
; ---------------------------------------------------------------------------
        ORG LD_TRAMP_ROM
ld_tramp:
        ld a,(T_ADDR)
        dec a                       ; SAVE->$FF, LOAD->0, V/M->1/2
        jr z,.load
        inc a                       ; SAVE->0, VERIFY/MERGE->2/3
        jr nz,.report               ; VERIFY/MERGE: still REPORT-C
.load:  ld a,(ix+0)
        dec a                       ; gate: A = type-1 -- $FF BASIC,
        cp 2                        ; 0/1 DATA, 2 CODE
        jr c,.bdat                  ; (0->$FF and 3->2 fall through)
        and 1                       ; $FF (BASIC) -> 1, 2 (CODE) -> 0
        xor 1                       ; 0 = BASIC, 1 = CODE
        ld l,(ix+13)
        ld h,(ix+14)
        jr .bs                      ; PB_START = param1 (the CODE start)
.bdat:  ld a,(ix+14)
        ld (PB_ANAME),a             ; the array name byte ($81/$C1, stock
                                    ; SA-DATA's C with SET 7 -- a valid
                                    ; VARS entry name)
        ld a,(ix+0)                 ; 31IW: re-stage the type.  The letter
        inc a                       ; load above clobbers the gate's A:
                                    ; (ix+0) is 1 numeric / 2 char here,
                                    ; so +1 gives the PB_TYPE 2/3 the
                                    ; engine's phase-6 gate expects
.bs:    ld (PB_START),hl            ; CODE: param1; DATA: the stock's HL
                                    ; = the array data ptr (0 = new array)
.bnm:   ld (PB_TYPE),a             ; 0 BASIC, 1 CODE, 2/3 DATA num/char
        ld a,$FF
        ld (PB_TARGET),a            ; target = calling task
        ld l,(ix+11)
        ld h,(ix+12)
        ld (PB_LEN),hl              ; datalen (CODE len / VARS len word)
        push ix
        pop hl
        inc hl                      ; name field (10 chars, space padded)
        ld de,PB_NAME
        ld bc,10
        ldir
        ld a,1
        ld (PB_NAMESRC),a           ; inline name (k_name83 takes the
                                    ; fixed len 10; no sentinel needed)
        ; call kernel: fn 12 (SAVE) or fn 13 (LOAD); return = sv_chk (3a:
        ; a failed keyword SAVE must raise report R, LOAD stays silent)
        ld a,(T_ADDR)
        add a,FN_SAVE_BAS           ; 0 = SAVE -> 12, 1 = LOAD -> 13
        ld hl,SV_CHK_ROM
        push hl
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_dispatcher
.report:
        jp REPORT_C_ROM
        ASSERT $ <= STUB_CAT

; ---------------------------------------------------------------------------
; CAT keyword trampoline + USR 1477 stub (proposal-load-save.md §5b).
; P-CAT's DEFW at $1B15 is patched to cat_tramp.  The keyword drives a
; CHUNKED FULL LISTING: the survivor cursor lives in the plate cell
; $5BE1, and every loop iteration calls fn 15, which reads the cursor
; from $5BE1 itself (the dispatcher's 31DU trap-entry restore clobbers
; HL, so registers cannot carry a parameter in), fills the $5B00 buffer
; with the next 16 entries (count at
; $5BE0) and writes the cursor for the following chunk back to $5BE1.  6a:
; the CAT keyword's own chunks are now 8 entries of 23 bytes (the 8-char
; base name, a 5-digit size and a 7-char type word filled in by the
; swt7_types pass --
; see swt7_main); TASK_L keeps its 12-byte id+status lines, and the two
; strides are picked at print time by the $80 sentinel in the cursor's
; hi byte ($5BE2).  The kernel
; return word lands here in .CONT (k_sysret restored $51=PAGE_ROM_HI,
; so the whole ROM is paged like in the 185 print phase) and the chunk
; is printed via RST 10 -- the same print loop that is proven on
; hardware.  The loop ends when the chunk count is 0 (end of the
; directory or an error), falling back through the STMT-RET the syntax
; layer already pushed.  No flag cell: fn 15 is a distinct function, so
; fn 14 / USR 1477 keeps its exact 185 behaviour.
; ---------------------------------------------------------------------------
        ORG STUB_CAT
stub_cat:
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_cat
        nop
        ASSERT $ == CAT_TRAMP_ROM

        ORG CAT_TRAMP_ROM
cat_tramp:
        call CL_ALL_ROM            ; clear + open channel S + pos (0,0)
        ld hl,0
        ld ($5BE1),hl              ; survivor cursor: start at the top
.loop:  ld hl,.cont
        push hl                    ; kernel return word -> back here
        di
        push af
        nextreg $51, PAGE_KERNEL
        ld a,FN_CAT_LIST
        jp k_dispatcher            ; fn 15 reads the cursor from $5BE1
.cont:  ld a,($5BE0)               ; entries in this chunk (written on
        or a                       ; every fn-15 exit, error included)
        ret z                      ; end of listing -> STMT-RET
        ld a,($5BE2)               ; 6a: the cursor's hi byte carries the
        cp $80                     ; TASK_L $80 sentinel -- the two
        jr z,.t12                  ; listings print with their own stride
        ld b,23                    ; 6a file slots: base+size+type+CR
        call CAT_CHUNK_ROM
        jr .loop
.t12:   ld b,12                    ; TASK_L: id+space+status+CR lines
        call CAT_CHUNK_ROM
        jr .loop
        ASSERT $ <= $0604            ; still inside the dead tape block

; ---------------------------------------------------------------------------
; k_mkroom (ROM slot 0, $0767 -- the stock tape flow the $075A trap
; killed): the stock type-0 pre-move.  A
; `LOAD "NAME.TAP"` fires the trap while the typed command line is LIVE
; workspace at E_LINE: the statement parser holds pointers into it and
; touches them again when the trap returns (statement close, temp
; cleanup).  The stock ROM never copies data across that line -- LD-CONT
; MAKES THE PAYLOAD'S ROOM FIRST (MAKE-ROOM at E_LINE-1): the live bytes
; ride up by BC = datalen and the workspace pointers are lifted the same
; way (ROM POINTERS $1664), and only then the data lands in the hole.
; The 31AB/31AC settles blitz-copied the payload across the live line:
; the returning parser then rebuilt its records INTO the landed program
; (probe 211659: a string record [0D][ptr $5CD1][len 11] pointing at the
; payload's own "hello world" quotes, written over the payload's last
; three bytes, and VARS/E_LINE doubled to PROG+2*param2+1).
;   Called by k_load_engine, near target only (the serving task is the
;   loading task, so raw $5Cxx = the loader's own plate).  Uses
;   (k_addr) = the hole bottom (PROG for a BASIC load, E_LINE-1 for the
;   1e phase C DATA append) and (k_ldlen) = the move size; both are
;   kernel labels, readable while the kernel page is mapped in slot 1,
;   which holds for the whole engine call.
;   1e phase C: the pointer lift is the stock POINTERS ($1664) walk --
;   ALL 14 dynamic words VARS($5C4B)..STKEND($5C65), full 16-bit
;   compare against the hole bottom, bumped by the move size when
;   their value is above it.  The old 7-word low-byte shortcut (a
;   31AB-era compromise) breaks when E_LINE/WORKSP straddle 8K pages,
;   and the DATA append NEEDS the E_LINE/CH_ADD lift (the stock
;   LD-CONT makes the payload's room at E_LINE-1).  For a type-0 load
;   the extra lifted words are harmless: k_fixup_prog overwrites
;   VARS/E_LINE right after the copy.
; ---------------------------------------------------------------------------
        ORG $0767
k_mkroom:
        ld hl,(STKEND_SV)
        ld de,(k_addr)              ; bottom of the moved block
        and a
        sbc hl,de                   ; HL = STKEND-bottom; CF = corrupt state
        ret c
        push hl
        pop bc                      ; BC = byte count
        ld de,(STKEND_SV)
        ld hl,(k_ldlen)
        add hl,de
        dec hl                      ; HL = STKEND+datalen-1 = new top byte
        ex de,hl                    ; DE = new top byte
        ld hl,(STKEND_SV)
        dec hl                      ; HL = old top byte (STKEND-1)
        lddr                        ; top-down move: [hole..STKEND-1] ->
        ; --- the stock POINTERS walk: words $5C4B..$5C65 ---
        ld hl,$5C4B
        ld b,14
.mkl:   ld e,(hl)
        inc hl
        ld d,(hl)                   ; DE = the word's value
        dec hl                      ; HL = the word's address
        push hl
        ld hl,(k_addr)
        or a
        sbc hl,de                   ; CF = hole bottom < value
        ld hl,(k_ldlen)
        jr nc,.mkn                  ; value <= hole: below the move
        add hl,de
        ex de,hl                    ; DE = value + size
.mkn:   pop hl
        ld (hl),e
        inc hl
        ld (hl),d
        inc hl
        djnz .mkl
        ret
        ASSERT $ <= $07B6

; ---------------------------------------------------------------------------
; 31KH roadmap 4g/4h: sc_loop, the S-LOOP-1 walk relay -- RELOCATED from
; the 13-byte $07A3 gap to the stock ROM's own dead filler $386E-$3CFF
; (1170 pure-$FF bytes; live code ends at $386D with its RET; see the
; SC_LOOP_ROM note above).  The 4h $D6 divert grew the relay past the
; old 13-byte budget, and the $2500 patch is a JP that reaches
; anywhere, so the whole relay moved; the old gap $07A3-$07B5 reverts
; to dead stock tape bytes (k_mkroom's RET at $07A2 and k_wpcl at
; $07B6 were never part of the move).  SCANNING's S-LOOP-1 ($24FF: LD C,A; then $2500:
; LD HL,$2596; CALL $16DC INDEXER; LD A,C; JP NC,$2684; LD B,0; LD C,(HL);
; ADD HL,BC; JP (HL)) consults the scan-func table on EVERY expression
; character, and the stock table ($2596, 12 [token][offset] pairs + $00)
; is byte-tight with 1-byte positive offsets that only reach routines
; within 255 bytes AFTER their entry -- the whole window is live ROM, so
; a $D3 pair cannot be added in place and the table cannot be relocated
; (any new home still has to reach the 12 stock routines at $25AF-$268D,
; which pins it to $2589-$25A8 = S-ATTR-S, live).  So instead of moving
; the table, the walk itself is intercepted: $2500's LD HL,$2596 is
; patched into JP sc_loop, and the relay replays the exact stock
; sequence from the $38xx home with THREE additions up front: A = $D3
; (the TASK_N token, stock OPEN #) diverts to sc_task, A = $D5
; (the K_INFO token, stock MERGE) diverts to sc_kinfo (10c), and
; A = $D6
; (the RECV token, stock VERIFY) diverts to sc_recv below.  The
; $D3 display text changes to TASK_N (the token table patch), typing
; still comes from the stock E-mode digit key, and the statement-
; position behaviour of $D3 is untouched -- only the EXPRESSION scanner
; gains the token.  All S-LOOP-1 entries pass $24FF (three JP $24FF
; sites, all right after RST 20 NEXT-CHAR, plus SCANNING's fall-through),
; so A always holds the current character at the relay; CH_ADD points
; AT the character (GET-CHAR semantics), exactly what sc_task expects.
; ---------------------------------------------------------------------------
        ORG $2500
        jp sc_loop                  ; the 3-byte LD HL,$2596 -> relay
        ASSERT $ == $2503           ; CALL $16DC (INDEXER) follows stock

        ORG SC_LOOP_ROM
sc_loop:
        cp $D3                      ; the TASK_N token?
        jp z,sc_task                ; -> the 4c function (sc_task at $085E
                                    ; stays in its vetted band)
        cp $D5                      ; 10c: the K_INFO token (stock MERGE)?
        jp z,sc_kinfo               ; -> the function below (sc_kinfo)
        cp $D6                      ; 31KH: the RECV token (stock VERIFY)?
        jp z,sc_recv                ; -> the 4h function below
        ld hl,$2596                 ; the stock $2500 LD HL,$2596's effect
        jp $2503                    ; back INTO the intact stock walk (CALL
                                    ; $16DC INDEXER / LD A,C / JP NC,$2684 /
                                    ; LD B,0 / LD C,(HL) / ADD HL,BC /
                                    ; JP (HL)) -- the relay only adds the
                                    ; three diverts, the walk itself stays
                                    ; stock-executed (21 bytes total)
        ASSERT $ == SC_RECV_ROM     ; sc_recv follows flush

; ---------------------------------------------------------------------------
; 31KH roadmap 4h: sc_recv -- the $D6 RECV value-returning function.
; 31KL FIX (THE 31KI SURVIVOR BUG): sc_recv PARKS THROUGH taskc_tail --
; the inline di/push af/NEXTREG/jp park was executed FROM SLOT 1 ($38xx),
; so the instruction fetch after the slot-1 bank swap read the KERNEL
; bank's $38xx instead of the jp: wild execution through the module
; page, killing the task right after the operand staging (the 31KJ
; probe verdict: MAGENTA standing, kernel beacons never reached; the
; mttest freeze's BLACK was the partner's reply-publish waiting for a
; RECV that derailed the same way).  Every other park (the USR stubs,
; sc_task, taskc_tail itself) executes from slot 0, which is never
; remapped.  31KI FIX (kept): `LET v=RECV <channel>`: the operand is a full numeric
; expression (one recursive SCANNING call).  The 31KH build entered
; SCANNING with CH_ADD still ON the $D6 token -- the S-LOOP-1 contract
; leaves it there (the walk's GET-CHAR fetch does not advance), so
; SCANNING's own RST $18 GET-CHAR re-fetched $D6, the walk hit the
; relay again and `jp z,sc_recv` recursed forever, stranding 4 stack
; bytes per turn (the call's RA + SCANNING's PUSH BC at $24FE, which
; the divert strands by never reaching its pop) until SP sank below
; the parked band and the walker's 31GA/31FK guard reaped the task --
; pmark's "RECV kills a task immediately".  The fix consumes the token
; with RST $20 NEXT-CHAR first, exactly the stock S-FN/$27BD pattern
; (and sc_task's hardware-proven `rst $20`), in BOTH passes: hoisted
; above the SYNTAX-Z branch, since RST $20 never touches the FLAGS
; sysvar (IY+$01) and both passes need it.  The channel pops via
; the stock STK-TO-A (byte semantics, REPORT-B on a bad range, POKE's
; value contract) into PB_TARGET ($5B00), then the fn 10 syscall runs
; the proven k_sys_read path: returns at once with BC = data when the
; caller's pending bit is set, otherwise blocks (STATE_BLOCKED +
; k_block_go) -- the kernel wake INJECTS the data byte into the saved
; frame's BC word, so the resume lands at recv_cont with BC = data
; exactly like the USR 1334 stub's proven flow.  recv_cont pushes BC
; with the stock STACK-BC and exits through S-NUMERIC (SET 6,FLAGS +
; S-CONT-1), sc_task's sc_cont contract.  The check pass mirrors
; sc_task: SCANNING validates the operand, then SET 6 + S-CONT-2.
; A failed read (bad channel, etc.) returns BC = $FF00|code, so the
; BASIC value carries the fail code -- the same value contract as
; TASK_N's spawn failures (65287 etc.).
; ---------------------------------------------------------------------------
        ORG SC_RECV_ROM
sc_recv:
        rst $20                     ; 31KI: NEXT-CHAR -- consume the $D6
                                    ; token (see the header: without this
                                    ; SCANNING re-serves the token to the
                                    ; relay and sc_recv recurses to death)
        call SYNTAX_Z_ROM           ; Z = syntax-check pass
        jr z,.chk
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: BLUE = sc_recv's run
        push af                     ; pass entered (the relay divert fired)
        ld a,1
        out ($FE),a
        pop af
        ENDIF
        call SCANNING_ROM           ; the channel expression -> calc stack
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: RED = operand scanned
        push af                     ; (the nested SCANNING returned)
        ld a,2
        out ($FE),a
        pop af
        ENDIF
        call STK_TO_A_ROM           ; A = the channel (REPORT-B guarded)
        ld (PB_TARGET),a            ; $5B00 -- k_sys_read's operand cell
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: MAGENTA = channel
        push af                     ; staged, about to park into fn 10
        ld a,3
        out ($FE),a
        pop af
        ENDIF
        ld a,FN_IPC_READ            ; fn 10, the USR 1334 kernel path
        ld hl,recv_cont             ; the kernel return word
        push hl
        jp TASKC_TAIL_ROM           ; 31KL FIX: park from SLOT 0.  sc_recv
                                    ; lives at $38xx = SLOT 1, and the
                                    ; 31KH/31KI inline park (di/push af/
                                    ; NEXTREG $51,kernel/jp k_dispatcher)
                                    ; fetched the post-NEXTREG instruction
                                    ; from the JUST-SWAPPED-IN KERNEL BANK's
                                    ; $38xx -- wild execution through the
                                    ; module page, the 31KJ probe's
                                    ; standing-MAGENTA verdict (staged,
                                    ; kernel never entered).  Every proven
                                    ; park (USR stubs, sc_task, taskc_tail)
                                    ; runs from slot 0, which is never
                                    ; remapped.  The return word rides
                                    ; under taskc_tail's AF hoard, the
                                    ; exact shape k_sysret's RET expects.
.chk:   call SCANNING_ROM           ; check pass: validate only
        set 6,(iy+$01)              ; numeric result, AFTER the operand scan
        jp S_CONT_2_ROM             ; the S-FN check-path exit
recv_cont:
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: CYAN = the syscall
        push af                     ; RETURNED (recv_cont reached, BC live)
        ld a,5
        out ($FE),a
        pop af
        ENDIF
        call STACK_BC_ROM           ; BC (data / $FF00|code) -> calc stack
        jp S_NUMERIC_ROM            ; SET 6,FLAGS + the scan continuation
        ASSERT $ <= SEND_STUB_ROM   ; send_stub follows (probe: at $38E0)

; ---------------------------------------------------------------------------
; 31KH roadmap 4g: send_stub -- the SEND statement front (MOVE retired).
; The P-SEND entry [08][2C][06][00][DEFW send_stub] leaves THREE values
; on the calculator stack: channel (bottom), value, mask (top).  31KM
; roadmap 4l: the mask is a full 16-bit number (bit n = task n, 0-15),
; popped with stock FP-TO-BC (the cat_num contract) into $5B02 (lo,
; tasks 0-7) + $5B03 (hi, tasks 8-15); channel and value keep POKE's
; STK-TO-A byte contract (REPORT-B on a bad range, low byte for
; 256-65535).  The cells are k_sys_publish's own operand cells
; ($5B00/$5B01/$5B02/$5B03 -- the SAME cells the USR 1324 stub reads),
; then the standard keyword handoff via taskc_tail: k_sysret's
; RET lands on STMT-RET (the proven cat_tramp/taskc_stub contract), and
; a failed publish stays silent like the USR form (fail code in BC +
; k_err, readable via task info x=7 lasterr).
; ---------------------------------------------------------------------------
        ORG SEND_STUB_ROM
send_stub:
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: BLUE = send_stub's RUN
        push af                     ; pass entered (the class-00 runtime)
        ld a,1
        out ($FE),a
        pop af
        ENDIF
        call FP_TO_BC_ROM           ; BC = mask, 16-bit (31KM 4l -- the
        ld a,c                     ; SEND statement contract is now the
        ld (PB_IPCM),a              ; full task mask, $5B02 = tasks 0-7
        ld a,b
        ld (PB_IPCH),a              ; $5B03 = tasks 8-15
        call STK_TO_A_ROM           ; A = value
        ld (PB_IPCD),a              ; $5B01
        call STK_TO_A_ROM           ; A = channel
        ld (PB_TARGET),a            ; $5B00
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: MAGENTA = all three
        push af                     ; staged, about to park into fn 9
        ld a,3
        out ($FE),a
        pop af
        ENDIF
        ld a,FN_IPC_PUBLISH         ; fn 9, the USR 1324 kernel path
        jp TASKC_TAIL_ROM           ; di/push af/bank/jp k_dispatcher

        ASSERT $ <= $3920           ; well inside the $386E-$3CFF filler
                                    ; (31KJ probe: send_stub at $38E0)

; ---------------------------------------------------------------------------
; 8c EXPAND-ONE SCROLL WRAPPER (roadmap 8c, the character-corruption fix).
; THE BUG (disassembly-proven 2026-12-14, the full engine walk $0DFE-$0EB5):
; the stock scroll engine moves the screen up one row as, per scanline
; s = 0..7, a 32-byte "hop" strip with DEST = S-$720 (the even path,
; B&7 = 0 -- $0E0D-$0E17) followed by a 224-byte bulk LDIR with DEST =
; SRC-$20 ($0E19-$0E29).  EXPAND-ONE calls it with B=$18, so S =
; addr(0,s) = $4000+s*$100 and the hop strips land at $38E0+s*$100 --
; EIGHT 32-byte strips: $38E0/$39E0/$3AE0/$3BE0 (invisible: the dead
; $FF filler; the plain build's patch code ends at $38D0, below the
; floor) and $3CE0/$3DE0/$3EE0/$3FE0 (glyph codes 28-31/60-63/92-95/
; 124-127 -- the hardware census: '<','>','\',']','^','_' garbled,
; '=','?','|','~' blanked, '@','[','a' clean in the $E0 gaps).  The
; CL-SCROLL path ($0DFE, B=$17) takes the odd path ($0E19: B&7 = 7,
; the "jr nz" SKIPS the -$720 strip every iteration) and never writes
; below $4000 -- EXONERATED, hardware AND disassembly agree.  On a
; real 48K the sub-$4000 dests are ROM (writes ignored); on NextMT
; slot 1 = WRITABLE page 13, so the strips spray screen bytes over
; the font plate -- the "corrupted characters" of long-line editing.
; THE FIX: remap slot 1 to the KERNEL page for the duration of the
; engine call -- the spray then hits page 16's free tail (kernel data
; ends at window $3756 = offset $1756, and the spray offsets
; $18E0-$1FFF are all free; the only live bytes there are the $3FF0
; syscall stack, stale in task context, and DI keeps any tick from
; switching context mid-spray).  The engine reads ONLY $4000+ (the
; walk sources are screen rows; proven by the same disassembly), so
; the remap is invisible to it.  THE SPLIT-PAGE SHAPE: the remap
; instructions sit at slot-1 addresses, so the byte right after each
; NEXTREG is fetched from the NEWLY mapped page -- the same-address
; pairing: the ROM half runs to $3924, the kernel half (ORG $3925 in
; the page-16 section below) continues at $3925 and runs to $392B,
; then the ROM half resumes at $392C.  THE Z80N NATIVE NEXTREG (ED 91
; rr nn) is MANDATORY here: it clobbers NO registers (B=$18 flows from
; the stock `LD B,$18` at $0D2B straight into the engine) -- the first
; attempt hand-rolled the $243B select-port dance, which remapped
; NOTHING, fell through into $FF filler (RST $38) and crashed task 0
; (park/resume thrash) while suppressing the scroll in children.
; The wrapper halves sit at $3920-$392D, inside the permanent gap
; between the s=0 ($38E0-$38FF) and s=1 ($39E0-$39FF) strips.
; ---------------------------------------------------------------------------
        ORG EXPAND_WRAP_ROM
expand_wrap:                        ; entered via the patched CALL at
                                    ; $0D2D (slot 0); slot 1 = page 13
        di                          ; no tick mid-spray: a tick would
                                    ; restore slot 1 = 13 and the rest
                                    ; of the walk would spray the font
        nextreg $51, PAGE_KERNEL    ; slot 1 -> page 16; fetch continues
                                    ; at $3925 in the KERNEL page
                                    ; (expand_wrap_k)
        ORG $392C
expand_wrap_r:                      ; kernel half restored slot 1 = 13,
                                    ; fetch resumed here in the ROM page
        ei
        ret                         ; -> $0D30, the stock POP AF / DEC A
        ASSERT $ <= $392E           ; ROM halves end at $392D, inside
                                    ; the $386E-$3CFF filler, clear of
                                    ; the $39E0 spray strip

; ---------------------------------------------------------------------------
; 10c roadmap: sc_kinfo -- the $D5 K_INFO value-returning function
; (MERGE retired).  `LET e=K_INFO <x>` is exactly the manual
; `POKE 23296,x: LET e=USR 1294` idiom as one expression function:
; the operand is a full numeric expression (one recursive SCANNING
; call), popped with the stock STK-TO-A (POKE's byte contract:
; REPORT-B outside 0-65535, low byte above 255) into the $5B00
; selector cell (23296) -- the same cell the info syscall reads at
; entry -- then the fn 5 kernel path (USR 1294's) via the proven
; slot-0 taskc_tail park (the 31KL lesson: sc_kinfo lives at $39xx =
; SLOT 1, so the bank-swap tail must run from slot 0).  The 31KI
; lesson applies too: the token is consumed with RST $20 NEXT-CHAR
; FIRST, hoisted above the SYNTAX-Z branch in BOTH passes -- without
; it the nested SCANNING re-serves $D5 to the relay and sc_kinfo
; recurses to death.  Check pass: validate the operand only, then
; SET 6,FLAGS = numeric result + the S-CONT-2 continuation (the
; S-FN pattern, no '?' marker on a good line).  Run pass return:
; BC = the info value or $FF00|code (the same silent-value failure
; contract as every USR syscall: bad selectors like x=0 return
; 65282, no report), STACK-BC pushes it and S-NUMERIC finishes.
; Statement-position $D5 (stock MERGE) is untouched: the stock
; LOAD/MERGE machinery still raises REPORT-C there (the 4c/4h
; precedent quirk), and the token-table patch below changes only
; the display text.
; ---------------------------------------------------------------------------
        ORG SC_KINFO_ROM
sc_kinfo:
        rst $20                     ; NEXT-CHAR: consume the $D5 token
        call SYNTAX_Z_ROM           ; Z = syntax-check pass
        jr z,.chk
        call SCANNING_ROM           ; the selector expression -> calc stack
        call STK_TO_A_ROM           ; A = x (POKE's byte contract)
        ld (PB_TARGET),a            ; $5B00 = 23296: the info selector
                                    ; cell -- exactly the manual POKE
        ld a,FN_TASK_INFO           ; fn 5, the USR 1294 kernel path
        ld hl,ki_cont               ; the kernel return word
        push hl                     ; under taskc_tail's AF hoard
        jp TASKC_TAIL_ROM           ; the slot-0 park: di/push af/
                                    ; NEXTREG $51,kernel/jp k_dispatcher
.chk:   call SCANNING_ROM           ; check pass: validate only
        set 6,(iy+$01)              ; numeric result, AFTER the operand scan
        jp S_CONT_2_ROM             ; the S-FN check-path exit
ki_cont:
        call STACK_BC_ROM           ; BC (value / $FF00|code) -> calc stack
        jp S_NUMERIC_ROM            ; SET 6,FLAGS + the scan continuation
        ASSERT $ <= $39E0           ; inside the filler, below the strip

; ---------------------------------------------------------------------------
; 6a cat_chunk: the shared chunk printer for the two cat_tramp
; listings (roadmap 6a).  B = bytes per entry -- 23 for the CAT file
; slots (8 base + ' ' + 5 size + ' ' + 7 type + CR), 12 for the TASK_L
; "id STATUS" lines -- and the entry count sits in the plate cell
; $5BE0 as before.  The push/pop pair around the byte loop carries
; the stride AND the entry counter across RST 10 (the old inline loop
; relied on C alone being EXX-protected by the print; the stack makes
; both immune, which is what lets one routine serve both strides).
; Lives in the same slot-1 dead filler as sc_kinfo, below the $39E0
; spray strip; cat_tramp reaches it with the whole ROM paged (the
; print phase's k_sysret already restored $51 = PAGE_ROM_HI).
; ---------------------------------------------------------------------------
        ORG CAT_CHUNK_ROM
cat_chunk:
        ld a,($5BE0)               ; entries in this chunk
        ld c,a
        ld ix,$5B00                ; the caller's CAT buffer
.e:     push bc
.c:     ld a,(ix+0)
        inc ix
        rst $10                    ; PRINT-A: streams the slot bytes
        djnz .c
        pop bc
        dec c
        jr nz,.e
        ret
        ASSERT $ <= $39E0          ; below the spray strip

; ---------------------------------------------------------------------------
; 6aa drv_tail: drv_parse's relocated body (the $0811 band trampolines
; here; see the drv_parse header for the full contract).  Same filler
; as sc_kinfo/cat_chunk, below the $39E0 spray strip.  Runs in the ROM
; page (slot 0) with the caller's plate live in slot 2 and STMT-RET on
; the stack, called from the stock $0632 CALL site and from erase_stub
; -- STK_FETCH_ROM ($2BF1) is a same-page call, and the report raise
; (RST $08) is position-independent.  THE TRIM'S CASE-FOLD TRICK:
; `or $20` maps exactly {c, c|$20} onto a lowercase letter, so only
; 'T'/'t', 'A'/'a', 'P'/'p' can match -- no other byte folds there.
; ---------------------------------------------------------------------------
        ORG $396C
drv_tail:
        call STK_FETCH_ROM         ; BC = len, DE = body
        ld a,b
        or c
        ret z                      ; empty string: no prefix, report O
        ld a,(de)
        sub '0'
        cp 2
        jr nc,.nd                  ; not a 0/1 digit
        ld (PB_DRIVE),a            ; the caller's plate cell
        inc de
        ld a,(de)
        cp ':'
        jr nz,.nd                  ; missing ':'
        inc de
        dec bc                     ; eat exactly the two prefix chars
        dec bc
        ld a,b
        or c
        ret z                      ; `d:` alone: the stock SA-NULL null
                                    ; flow (the $FF indicator refuses at
                                    ; the kernel side, the saver's R)
        ld a,b                     ; (or c above loaded B|C into A -- the
        or a                       ; >= 256 test needs B alone)
        jr nz,.f                   ; >= 256 chars: refuse
        ld a,c
        cp 5
        jr c,.v                    ; < 5: no ".TAP" suffix possible
        ld h,0                     ; -- trim a trailing ".TAP" --
        ld a,c
        sub 4
        ld l,a                     ; HL = len-4 (H = 0)
        add hl,de                  ; HL = &suffix[0]; DE survives
        ld a,(hl)
        cp '.'
        jr nz,.v                   ; no suffix: validate the full name
        inc hl
        ld a,(hl)
        or $20                     ; {c, c|$20} -> lowercase: the exact
        cp 't'                     ; 2-to-1 fold, only 'T'/'t' matches
        jr nz,.v
        inc hl
        ld a,(hl)
        or $20
        cp 'a'
        jr nz,.v
        inc hl
        ld a,(hl)
        or $20
        cp 'p'
        jr nz,.v
        ld a,c
        sub 4
        ld c,a                     ; C = the trimmed length
.v:     ld b,c                     ; B = the raw length (after any trim);
        ld l,e                     ; one pass counts AND validates the
        ld h,d                     ; effective name: C counts up from 0,
        ld c,0                     ; a space ends it, a '.' or a byte
.s1:    ld a,(hl)                  ; >= $7F refuses, B guards the end
        cp ' '
        jr z,.ok
        cp '.'
        jr z,.f                    ; dotted: a non-TAP ext can never match
        cp $7F
        jr nc,.f                   ; garbled / the $FF null indicator
        inc c
        inc hl
        djnz .s1
.ok:    ld a,c
        or a
        jr z,.f                    ; empty (e.g. " "): refuse
        cp 9
        jr nc,.f                   ; base > 8: report F, never truncate
        ret                        ; BC/DE ready for the stock copy
.f:     rst $08
        db $0E                     ; F: Invalid file name (stock Fa)
.nd:    rst $08
        db $17                     ; O: Drive# needed
        ASSERT $ <= $39E0          ; below the spray strip


; ---------------------------------------------------------------------------
; 8c THE PATCHED CALL SITE: EXPAND-ONE's engine call.  Stock bytes at
; $0D2B-$0D2F: [06 18][CD 00 0E] = LD B,$18; CALL $0E00.  ONLY the CALL
; operand is repointed at expand_wrap; B=$18 keeps its stock setup and
; NOTHING in the wrapper clobbers it on the way to the engine.
; ---------------------------------------------------------------------------
        ORG $0D2D
        call EXPAND_WRAP_ROM
        ASSERT {b $0D2B} == $06 && {b $0D2C} == $18 ; stock LD B,$18
        ASSERT {b $0D30} == $F1 && {b $0D31} == $3D ; stock POP AF/DEC A

; ---------------------------------------------------------------------------
; 31GB WILD-PARK PC LATCH (k_wpcl, $07B6 -- the dead stock tape-loading
; state machine; same verdict class as k_mkroom's $0767 placement:
; scanrefs zero control-flow references into $07B6-$07EF, no fall-through
; -- k_mkroom's djnz walk ends in a ret well before $07B6 -- and the only
; stock entry, the tape pilot at $075D, is stub_reset since 2026-11-29;
; the range's patch allowance widened 0767-07BF -> 0767-07EF for it).
;
; THE INSTRUMENT: entered from tick_stub's tail-jump with the FULL
; 11-word frame pushed and slot 1 still holding the interrupted task's
; LIVE mapping (the NEXTREG moved here from the stub for exactly this
; window). A parked SP below $E000-$FFFF = the wild-park class (the
; 31GA rule); the frame's [SP+22] word -- the SAME word the resume
; guard and k_resume read -- is the interrupted PC, and through the
; live slot it is readable in EVERY band including slot 1 ($2000-
; $3FFF), where our walker parks ($2F6E) and where a kernel-side read
; would come too late (the bank swap destroys the view). Latch it into
; the page-12 latch band $000D/$000E -- 31JY: moved from $08AA/$08AB,
; which sat inside 31JS sc_task's sc_cont (`call $2D2B` hi byte + the
; `jp $26C3` opcode; a wild park would have corrupted the TASK_N
; return path) -- the dead k_errw filler keeps the same always-mapped
; slot-0 page, so the write lands even now; the retired tick mirror
; painted the old cells at $4102/$4103.
; A walk has EXACTLY ONE wild park (the walker is reaped at its next
; pick), so NO sticky flag and NO boot init: the cells hold their stock
; tape bytes until the first wild park of the boot. Known edge: a park
; within 22 bytes below $E000 tests legal here (SP+22 crosses the
; band) and is not latched -- the 31GA guard still refuses the resume;
; only the witness misses.
; ---------------------------------------------------------------------------
        ORG $07B6
k_wpcl: ld hl,22                    ; [SP+22] = the interrupted PC
        add hl,sp
        ld a,h
        cp $E0                       ; legal parked SP = $E000-$FFFF
        jr nc,.wpn                   ; legal: no latch
        ld a,(hl)
        ld ($000D),a                 ; pc lo
        inc hl
        ld a,(hl)
        ld ($000E),a                 ; pc hi
.wpn:   nextreg $51, PAGE_KERNEL     ; moved from tick_stub (31GB)
        jp k_tick
        ASSERT $ <= $07EF

; 31HT: the ERASE keyword stub.  P-ERASE's stock class $0A runs CLASS-0A
; (SCANNING) first, so by the time CLASS-00 jumps to the DEFW = here the
; quoted name is a string on the CALCULATOR stack, and SYNTAX-S has
; STMT-RET ($1B76) on the machine stack -- the proven cat_tramp
; contract, no extra return word.  The upper ROM half is mapped in the
; statement context, so STK-FETCH ($2BF1) is callable directly: 31HU
; reroutes the call through drv_parse, which STK-FETCHes and then eats
; the mandatory `d:` prefix (BC -= 2, DE += 2, drive -> PB_DRIVE) or
; raises report O "Drive# needed" -- the same contract SAVE-ETC names
; now follow.  Then the standard keyword handoff: the
; dispatcher saves the registers (the 31DU trap-restore kills only HL,
; so BC/DE arrive live at k_sys_erase), and k_sysret's RET lands on
; STMT-RET.
        ORG ERASE_STUB_ROM
erase_stub:
        call DRV_PARSE_ROM         ; BC = len, DE = body, d: prefix eaten
        di
        push af
        nextreg $51, PAGE_KERNEL
        jp k_disp_erase
        ASSERT $ <= $07EF

        ; (the k_slotwit ROM routine of 31C4-31C6 was removed in
        ; 31C7: its called-routine plate writes never landed at the
        ; crossings -- 221430 m 0, 221440 m 0 with the far-gated scf
        ; never firing -- so the slot witnesses now read NEXTREG
        ; INLINE in k_getc's own context, the class that provably
        ; lands. The dead-tape-flow space below is free again.)
        ASSERT $ <= $07F0           ; $0605-$0735 is LIVE (the SA/LD command
                                    ; syntax machinery -- 31AD briefly broke
                                    ; it and every LOAD line died at "?");
                                    ; this new home is the stock tape flow
                                    ; the $075A trap killed, and it ends well
                                    ; before the live $08B4+ code

; ---------------------------------------------------------------------------
; 31EF RAISE-TIME WITNESS: patch ERROR-1 at $0008 (the RST $08 entry,
; 8 bytes: LD HL,($5C5D) / LD ($5C5F),HL / JR $0053) to a trampoline.
; The 041746 rotating history proved the print state was HEALTHY one
; tick before the crash and the corrupt state lived LESS THAN ONE
; TICK -- inside the print's own execution, between two tick paints.
; The only observer inside that window is the raise itself: when a
; report-5 ("Out of screen") fires, the stub paints the exact PO-SCR
; operands -- S_POSN line byte, DF_SZ, S_POSN col, DF_CC lo/hi --
; into display cells $40A8-$40AC BEFORE the error machinery resets
; them.  Non-report-5 errors take the original path unmodified (the
; stub costs ~9 T-states).  The cells ride row 5 line 0 (post-crash
; scroll: row 4 line 7); the ticks never touch them, so they hold
; THE RAISE STATE until the screenshot.  Stack contract preserved:
; the RST-pushed return address (pointing at the inline code byte)
; stays on the stack for ERROR-2; AF saved around the paint.
; ---------------------------------------------------------------------------
        ORG $07F0
k_errw: ; 31GX (guard-cleanup step 4 of 6): the report-5 witness is
        ; RETIRED -- the .ew5 paint (PO-SCR's operands S_POSN line,
        ; DF_SZ, S_POSN col, DF_CC lo/hi to $40A8-$40AC), the
        ; $0890/$08A0 latch slots and the $089C counter are all gone;
        ; the stub is now PURE STAGING.  The stack contract is
        ; untouched: the RST-pushed DEFB address stays at (SP) for
        ; $0053's POP HL.
.ewdone: ld hl,($5C5D)          ; the original ERROR-1 semantics
        ld ($5C5F),hl
        ; 31GN/31GP RAISE-TIME ERROR FRAME.  The 31GM witness (061226)
        ; read ERR_SP = $FF4F holding $1B76 = STMT-RET -- the child's
        ; FIRST command-cycle staging, unwound by the auto-run path
        ; and churned by the statement machinery, so ERROR-2's
        ; SP:=(ERR_SP) lands the error's fate-RET on the statement
        ; machine's own word: "statement ended" -> the interpreter
        ; continues at the next statement = the swallowed reports
        ; (M3 S77, seven runs).  Any pre-run arm is overwritten by
        ; the last command cycle, so the only reliable moment is
        ; HERE, at the raise, in the raising task's own context.
        ; FLAGS.7 (IY+01) = a program is running.
        ;
        ; 31GP: THE FATE WORD IS $0F2C, NOT $107F.  The 31GN single
        ; $107F word at $FF56 was FATAL (061240/061254): MAIN-1
        ; ($107F) is only the CONTINUATION -- with FLAGS2.4 CLEAR
        ; (the auto-run child never touched the editor, unlike the
        ; typed-in runner) it takes the QUIET path ($1026: POP HL ->
        ; ERR_SP, RET NZ into the word BELOW the fate word) and the
        ; word below = the top-of-RAM bytes = a RET into garbage ->
        ; $0000 -> the cold start = THE REBOOT, no report printed.
        ; On stock those below-words are the real command-cycle
        ; frames, which we cannot fake.  So the fate word now IS
        ; the cycle entry $0F2C itself: entered with SP=$FF58 it
        ; re-stages a REAL frame on the live stack (push old ERR_SP
        ; = $FF56, push $107F, ERR_SP:=SP) and CALLs $15D4 -- the
        ; same report-print every command cycle uses ("0 OK" is
        ; report code $FF) -- so the report text prints and the
        ; task parks at its prompt: real Sinclair semantics.  The
        ; safety word at $FF58 = $0F2C: any later quiet-path RET
        ; re-enters the cycle instead of the top-of-RAM garbage.
        ; KNOWN EDGE (documented): a COMPLETED command cycle's
        ; 3-pop unwind would load ERR_SP from [$FF58] = $0F2C (a
        ; code address); unreachable in the confirmation flow (the
        ; cycle sits inside $15D4's input loop until key input).
        ; Edit/input mode (FLAGS.7=0) keeps the real staged frames.
        ;
        ; 31GQ: THE NESTED-RAISE LOOP BREAK + THE REPORT-POSITION
        ; HOMING.  The 31GP run (061302) got further than ever: the
        ; child reached 280, the raise fired, the cycle ran, and the
        ; report print STARTED (text landed at DF_CC=$504A = plate
        ; row 18) -- but the print's position check read S_POSN
        ; (line 6, col 23) against DF_SZ=2: line 6 > 2 is the lower
        ; "out of screen" (report 5) raised INSIDE the report print.
        ; The nested report-5 -> k_errw -> our staging AGAIN -> the
        ; cycle re-entered -> the report print raised again = the
        ; infinite self-contained loop = THE 061302 FREEZE (no stack
        ; growth: the staging resets ERR_SP:=$FF56 every round).
        ; 31GR: THE PREMISE ITSELF WAS WRONG -- the full ROM walk
        ; (061312 verdict) shows $0F2C is NOT a "report print"
        ; service at all: it is the COMMAND-LINE EDITOR LOOP (stage
        ; a frame, then CALL $15D4 = the key-read/echo loop, then
        ; dispatch EDIT keys).  The report print lives at $130F+,
        ; reached on stock from MAIN-2's ($12A2) error path via "JR
        ; Z,$1303": HALT one frame -> $1304: RES 5,FLAGS; BIT 1,
        ; FLAGS2 -> $130F: A := ERR_NR (the pending code, set by the
        ; stock $0053) -> DEFADD := 0 and stream fixups -> $132C:
        ; CALL $0D6E = THE STOCK LOWER-SCREEN PREP (CL-ALL the lower
        ; area, CL-SET the position from DF_SZ, DF_SZ := 2, fill the
        ; attributes) -- THE HOMING IS BUILT INTO THE STOCK PRINT, so
        ; the 31GQ hand-homing is removed (its S_POSN values were
        ; wrong in the ROM's subtractive convention anyway) ->
        ; $1332+: print the CODE LETTER (code+7 via $15EF = 'B' for
        ; code 11), ' ', the MESSAGE from the $1391 table via $0C0A
        ; ("Integer out of range" lives at $142A), ", ", PPC
        ; ($5C45), ':', SUBPPC ($5C47) = "B Integer out of range,
        ; 280:2" -> $138E: JP $12AC = MAIN-2's prompt loop, DIRECT
        ; (no RET, no frame dependency; $0F2C stages its own frame
        ; from there on).  Entered with ERR_NR/PPC/SUBPPC already
        ; correct (the interpreter's own per-statement state), this
        ; is the stock flow for an error in a running program.
        ; The .ew5 paint stays: with the stock prep a report-5
        ; should never fire, so $40A8-$40AC staying stock = success.
        ; (2) NESTED DETECT -- the safety word at $FF58 stays $1303
        ; (pushes go DOWN from $FF56, nothing writes up there): a
        ; second entry with [$FF58].lo = $03 means the report
        ; machinery itself raised; fate := the HALT-park below (the
        ; task parks alive, ticks alive, no reboot, no kernel
        ; damage).  Self-kill was ruled out: k_sys_kill refuses
        ; id==k_cur.  The .ew5 slot-2-page and stack-pair instruments
        ; were cut to fund this tail.
        bit 7,(iy+$01)
        jr z,.ewstock
        ; --- first raise: fate := $1303, the stock report-print path
        ld hl,$1303
        ld ($FF56),hl           ; the fate word: MAIN-2's error path
        ld ($FF58),hl           ; the safety word below the fate word
        ld hl,$FF56
        ld ($5C3D),hl           ; ERR_SP := $FF56
        ; 31GX (guard-cleanup step 4 of 6): the nested-detect
        ; ([$FF58].lo = $03) and the .ewpark HALT-park are RETIRED --
        ; the stock $1303 path is frame-independent, so a nested
        ; raise simply re-runs the same stock flow; the park was the
        ; 31GQ-era loop-break that the 31GR confirmation made
        ; unreachable in healthy flow.
.ewstock: jp $0053                ; -> ERROR-2
        ASSERT $ <= $0811       ; k_errw ends here; the 31HU helpers follow
        ASSERT $ <= $08B4        ; the live $08B4+ code must stay clear

; ---------------------------------------------------------------------------
; 31KA roadmap 4d: taskc_stub -- the TASK_C keyword front (ROM $08A4, the
; vetted sc_task band tail; 15 of the 16 free bytes). Entered from
; P-CLOSE's CLASS-00 jump with STMT-RET on the machine stack (statement
; context, both ROM halves mapped) and the two CLASS-08 expressions on
; the calculator stack: the stock TWO-PARAM ($1E85, POKE's fetch) takes
; the top value into A (the state) and the next into BC (the task id),
; raising REPORT-B on a bad integer. The id lands in the syscall param
; block at PB_TARGET (what k_sys_kill/pause/resume read) and the state
; at PB_TCTL; A = FN_TASK_CONTROL and the fixed 9-byte bank-swap tail
; (taskc_tail, in the dead stock NMI block at $006A -- the front cannot
; hold it: the 31JY lesson keeps executed code out of $088A/$08BB-class
; latch cells, and ROM-low has no other vetted hole) enters the
; dispatcher. The kernel's k_sys_taskctl routes the state; failures are
; SILENT (carry + $FF00|code + k_lasterr, the ERASE/USR contract -- a
; report-R raise needs a return word this hole cannot host; revisit if
; wanted).
; ---------------------------------------------------------------------------
        ORG TASKC_STUB_ROM
taskc_stub:
        call TWO_PARAM_ROM         ; state -> A, id -> BC (REPORT-B guarded)
        ld (PB_TARGET),bc          ; the target id at the param block
        ld (PB_TCTL),a            ; the state byte
        ld a,FN_TASK_CONTROL
        jp TASKC_TAIL_ROM         ; registers ride the jp
        ASSERT $ <= $08B4         ; ME-CONTRL's band stays clear

; ---------------------------------------------------------------------------
; 31HU drv_parse (6aa: body = drv_tail below): the mandatory drive prefix
; AND the TAP-suffix trim + base gate for every SAVE-ETC name.  Patched
; into the CALL $2BF1 target bytes at $0632-$0633 (the STK-FETCH call at
; $0631 inside SAVE-ETC's runtime name build), so the names of SAVE / LOAD
; / ERASE all pass through here -- and erase_stub ($07D0) calls it
; directly for the same contract.  Identical to STK-FETCH (BC = len, DE =
; body) except: the first two characters must be `d:` with d = 0/1: they
; are EATEN (BC -= 2, DE += 2) and the drive lands in the caller's plate
; cell PB_DRIVE ($5B06); a trailing `.TAP` (any case) is EATEN too
; (BC -= 4) BEFORE the $0648 10-char truncating copy, so an explicit
; `SAVE "1:EIGHTCHR.TAP"` (12 chars) survives whole -- the stock budget
; stays 10 and the stock >10 Fa raise stays as a dead fallback for a
; genuinely over-long bare name.  THE 6aa BASE GATE: after the trim the
; effective name (up to the first space) must be 1..8 printable dotless
; characters (no byte >= $7F, no '.'): a longer base, a dotted name (a
; non-TAP extension can never match -- every NextMT file is a .TAP) or a
; garbled one raises report F "Invalid file name" (RST $08 / DB $0E,
; the stock Fa code, the same k_errw-staged form as report O; the stack
; still holds STMT-RET, the proven raise contract) -- NEVER a silent
; truncation (pmark's rule: the stock one-to-ten gate silently trimmed
; `EIGHTCHR.TAP` to `EIGHTCHR.T`, so LOAD/ERASE hunted a file that
; cannot exist while SAVE "worked" by forced-extension accident).
; The prefix refusals -- empty string, non-digit, digit > 1, missing
; ':' -- keep report O "Drive# needed".  An EMPTY name after the
; prefix (`SAVE "1:"`) returns BC = 0 untouched: the stock SA-NULL
; flow stages the $FF null indicator that the kernel-side parser
; refuses as badname -- the saver's R "Save error" parks exactly as
; before.  The kernel-side twin of this validation is k_name_arg (the
; f$/inline paths return ERR_BADNAME there instead of raising; the USR
; contract forbids stopping the program).
; ---------------------------------------------------------------------------
        ORG DRV_PARSE_ROM
drv_parse:
        jp drv_tail                ; 6aa: the body moved wholesale to the
                                 ; $396C dead filler -- the band was exactly
                                 ; full (sv_chk abuts at $0856) and the
                                 ; .TAP trim + the base gate never fit.
                                 ; The vacated $0814-$082D bytes revert to
                                 ; the stock LD-CONTRL tape bytes, never
                                 ; executed (the $075A SA-ALL trap diverts
                                 ; every tape command to ld_tramp).
        ASSERT $ <= $082E

; ---------------------------------------------------------------------------
; 31HU cat_num: CAT's drive operand.  CAT is now a class-0B command
; (the $1B14 class byte patched $00 -> $0B), so the keyword rides the
; SAVE-ETC machinery at $0605 with T_ADDR = ($1B14+1)-$E0 = $35; this
; helper is patched into the CLASS-0A CALL target bytes at $060F-$0610.
; Every other T_ADDR (0-3 = SAVE/LOAD/MERGE/VERIFY) takes .stock, so
; the stock operand flow is untouched.  T_ADDR $35 parses CAT's own
; operand instead: FETCH-NUM (CR or ':' -> zero, so a bare CAT lists
; drive 0; anything else is an integer expression), SYNTAX-Z returns
; in syntax mode -> the stock $0611 flow unwinds cleanly (SA-DATA ->
; CHECK-END; the trampoline is never reached in syntax mode).  Runtime:
; FP-TO-BC -> BC must be 0/1 (else report O "Drive# needed"), the drive
; lands in the caller's plate cell $5BE3, the $0611 return word is
; dropped and cat_tramp takes over -- STMT-RET is still on the stack,
; the proven cat_tramp contract.  fn 15 (k_sys_catl) reads the drive
; cell and selects the card per call, so the x=20 sticky card of CAT_TAP
; (USR 1477 / fn 14) is untouched.
; ---------------------------------------------------------------------------
        ORG CAT_NUM_ROM
cat_num:
        ld a,($5C74)             ; T_ADDR (staged by SAVE-ETC at $0608)
        cp $35                   ; CAT
        jr nz,.stock
        call FETCH_NUM_ROM       ; CR/':' -> zero, else EXPT-1NUM
        call SYNTAX_Z_ROM
        ret z                    ; syntax pass: stock unwind from $0611
        call FP_TO_BC_ROM        ; BC = the operand
        ld a,b
        or a
        jr nz,.nd
        ld a,c
        cp 2
        jr nc,.nd
        ld a,c
        ld (CAT_DRV),a           ; the caller's plate cell ($5BE3)
        pop bc                   ; drop the $0611 return word
        jp CAT_TRAMP_ROM
.stock: jp CLASS_0A_ROM          ; SAVE/LOAD/MERGE/VERIFY: stock operand
.nd:    rst $08
        db $17                   ; O: Drive# needed
        ASSERT $ <= $0890        ; the retired-latch band ends here
        ASSERT $ <= $08B4        ; the live $08B4+ code must stay clear

; ---------------------------------------------------------------------------
; 31JR sv_chk (roadmap 3a): the SAVE/LOAD keyword return check, in the
; retired 31EO latch band.  ld_tramp pushes this word instead of
; STMT-RET, so after the kernel round trip (k_sysret restored slot 1
; = the ROM's upper half, interrupts on) the machine stack still holds
; STMT-RET -- exactly the stack state drv_parse raises report O from,
; the proven k_errw contract.  The dispatcher's carry result survives
; k_sysret (NEXTREG/EI/RET leave flags untouched): success returns
; straight to STMT-RET (the stock statement loop, NEWPPC autorun
; intact); a failed keyword SAVE raises report R "Save error" (the
; message at $1525, the stock "Tape loading error" footprint -- dead on
; this system, the tape pilots are repurposed, so no stock path can
; ever raise $1A) and the program stops at the prompt: a user must
; NEVER think a failed SAVE succeeded (pmark's words: otherwise he
; could lose data).  A failed LOAD stays silent -- the old contract:
; the code rides back in BC/$FF00|code and the sticky k_lasterr
; (INFO x=7 / USR 1294), readable without stopping the program.
; T_ADDR ($5C74) still reads 0/1 in the caller's live plate here
; (k_sys_exit re-applied the caller's own TCB PAGES[0] just before).
; ---------------------------------------------------------------------------
        ORG SV_CHK_ROM
sv_chk: ret nc                   ; success: -> STMT-RET (the stack word)
        ld a,(T_ADDR)            ; 0 = SAVE, 1 = LOAD
        or a
        ret nz                   ; LOAD keeps the silent code contract
        rst $08
        db $1A                   ; R: Save error
        ASSERT $ <= $0890

; ---------------------------------------------------------------------------
; 31JS roadmap 4c: sc_task, the TASK_N value-returning function
; ($085E -- the retired 31EO latch band + the dead stock tape-load
; control code $0891+; scanrefs zero references into $085E-$08B3 from
; live code, the only in-band hit is the dead tape loop's own DJNZ, and
; ME-CONTRL at $08B6 is referenced from $07C4 -- the $08B4+ clear
; boundary stands).  Entered from sc_loop's $D3 divert with CH_ADD
; pointing AT the token (the S-LOOP-1 contract); follows the S-RND
; function pattern byte-for-byte in shape:
;   check pass (SYNTAX-Z, FLAGS bit7 = 0): validate only -- the S-BRACKET
;   pattern (RST 20 NEXT-CHAR past the token, CALL SCANNING when a
;   string literal follows validates it and raises REPORT-C at the
;   right position on a malformed one), then SET 6,FLAGS = numeric
;   result (AFTER any string scan that set the string bit) and the
;   S-CONT-2 continuation.  No '?' marker on a good line: the check
;   pass never fails.
;   run pass: RST 20 fetches the character after the token.  No '"'
;   -> the bare form: fn 1 create, exactly USR 1264.  A '"' -> the file
;   form: SCANNING evaluates the string expression onto the calculator
;   stack (a general string expression, the S-BRACKET recursion), then
;   STK-FETCH (BC = length, DE = body) and the body pointer + length
;   are staged into the plate cells PB_SPBODY/PB_SPLEN with PB_SPSRC=2
;   (consumed-and-cleared by k_sys_spawn at entry -- strictly one call
;   per set, so no stale flag can leak into a later USR 1344 f$ spawn).
;   Both forms ride the proven USR-stub contract (return word under the
;   AF hoard, DI before the bank swap, direct A=fn entry into
;   k_dispatcher) -- the same flight class as MTTEST's USR-1344 spawn
;   from inside a LET, hardware-proven since 31DH.
;   sc_cont: the kernel round trip returned with BC = the new task id
;   or $FF00|code (silent value failure, the same contract as every
;   USR syscall: no report, code sticky in k_lasterr INFO x=7) and
;   slot 1 = ROM upper.  STACK-BC pushes BC as the numeric result and
;   S-NUMERIC sets the numeric flag + continues the scan at the
;   character after the token (CH_ADD already advanced by the head's
;   RST 20; the parked child's LOAD/autorun flight is the kernel's
;   business, k_spawn_check as-is).
;   The AF hoard at dispatch carries the fn number, not the caller's
;   A -- harmless: the success path's continuation re-fetches A via
;   S-CONT-2's GET-CHAR, and the error path overwrites A with the code.
;   Statement-position $D3 (stock OPEN #) is untouched and can still
;   raise its stock errors; a string after a statement-position $D3
;   reaches this routine through CLASS-0B's operand scan (a documented
;   quirk: `TASK_N"1:X"` as a command opens a stream after spawning).
; ---------------------------------------------------------------------------
        ORG SC_TASK_ROM
sc_task:
        call SYNTAX_Z_ROM           ; Z = syntax-check pass
        jr z,.chk
        rst $20                     ; NEXT-CHAR: the char after the token
        cp $22                      ; '"' -- the file form?
        jr z,.file
        ld a,FN_TASK_CREATE         ; bare form: exactly USR 1264
        jr .go
.chk:   rst $20                     ; check pass: validate only (NEXT-CHAR
        cp $22                      ; past the token; the S-BRACKET pattern
        jr nz,.chkn                 ; for the optional string expression)
        call SCANNING_ROM
.chkn:  set 6,(iy+$01)              ; numeric result, AFTER any string scan
        jp S_CONT_2_ROM             ; the S-FN check-path exit
.file:  call SCANNING_ROM            ; the string expr -> calculator stack
        call STK_FETCH_ROM           ; BC = length, DE = body
        ex de,hl                    ; HL = body (BC keeps the length)
        ld (PB_SPBODY),hl
        ld (PB_SPLEN),bc
        ld a,2
        ld (PB_SPSRC),a             ; pointer form: k_sys_spawn's branch
        ld a,FN_SPAWN_RUN           ; the file form: USR 1344's kernel path
.go:    ld hl,sc_cont               ; the kernel return word
        push hl
        di                          ; close the EI window over the bank swap
        push af                     ; the AF hoard (see the header note)
        nextreg $51, PAGE_KERNEL
        jp k_dispatcher             ; A = fn, the k_disp_* entry contract
sc_cont:
        call STACK_BC_ROM            ; BC (id / $FF00|code) -> calc stack
        jp S_NUMERIC_ROM            ; SET 6,FLAGS + the scan continuation
        ASSERT $ <= $08B4           ; ME-CONTRL's band must stay clear

        ORG $0008
        jp k_errw               ; ERROR-1 -> the witness trampoline
        db 0,0,0,0,0            ; filler: the original 8-byte block
        ASSERT $ == $0010        ; RST $10 (PRINT-CHAR) starts here


; ---------------------------------------------------------------------------
; USR 1885 -- SOFT RESET stub (2026-11-29, $075D: the 10 bytes between
; the SA-ALL trap and k_mkroom).  Kills all tasks and restarts task 0
; as if from a fresh boot.  No fn byte and no dispatcher: this is a
; one-way trip, so the 10-byte stub contract is spent on the entry
; itself.  The stub banks the bootstrap bank (NEX bank 9 = pages 18/19)
; back into slot 6 at its power-on address $C000 and jumps to rst9
; there; rst9 wipes the live world and re-enters boot.  Called from any
; task: the caller's stack is abandoned and nothing ever returns to
; BASIC.
;
; WHY THIS ADDRESS IS DEAD (the 31CY stub at $0736 froze every typed
; LOAD): $0736-$0759 is the live SA/LD descriptor builder that our
; own relocated syntax machinery jumps into ($0714 JR -> $073A,
; $069D JP -> $075A), and $075A is the SA-ALL trap itself.  But the
; trap diverts EVERYTHING to ld_tramp, so the original code after it
; -- T_ADDR dispatch to the tape pilot/SA-NAME ($075D-$0766) -- has no
; fall-through and no references (tools/scanrefs.py: zero hits); the
; same tape-is-dead verdict that made $0767 (k_mkroom) safe covers
; these 10 bytes too.
; ---------------------------------------------------------------------------
        ORG SA_ALL_ROM
        jp ld_tramp
        ASSERT $ == SA_ALL_ROM+3

        ORG STUB_RESET
stub_reset:
        di                           ; no tick may observe the half-wiped world
        nextreg $56, ENTRY_BANK*2    ; slot 6 := bootstrap page 18 ($C000)
        jp rst9
        nop
        nop
        ASSERT $ == STUB_RESET+10
        ASSERT $ == $0767            ; k_mkroom starts here -- no overlap

; SA-ALL patch note: the displaced "LD A,($5C74)" at $075A-$075C is the
; org above; ld_tramp re-reads T_ADDR itself.

; P-CAT entry (31HU): the class byte is patched $00 -> $0B, so CAT rides
; CLASS-0B -> SAVE-ETC ($0605) exactly like SAVE/LOAD: T_ADDR =
; ($1B14+1)-$E0 = $35, and the CALL $1C8C at $060E is redirected to
; cat_num, which parses CAT's own numeric drive operand.  The DEFW is
; dead in class-0B (a 1-byte table entry), so its bytes return to the
; stock CAT-ETC target -- only $1B14 differs from the stock ROM now.
        ORG P_CAT_ROM
        db $0B
        dw $1793
        ASSERT $ == P_CAT_ROM+3

; P-ERASE entry ($1B10): the stock class $0A (string expression via
; CLASS-0A/SCANNING; a numeric operand dies as "Nonsense in BASIC") and
; the $00 terminator stay; the DEFW is redirected from CAT-ETC ($1793)
; to erase_stub (31HT).
        ORG P_ERASE_ROM
        db $0A
        db $00
        dw ERASE_STUB_ROM
        ASSERT $ == P_ERASE_ROM+4

; P-CLOSE entry (31KA roadmap 4d): CLOSE # is retired and token $D4 is
; TASK_C. The stock 5-byte entry [$06][$00][DEFW $16E5 CLOSE] becomes
; [$08][$00][DEFW taskc_stub]: CLASS-08 (EXPT-2NUM, the POKE class)
; parses `<task-id>,<state>` as two comma-separated numeric expressions
; onto the calculator stack (state on top), CLASS-00 then jumps to the
; stub -- and CHECK-END ($1BEE) pops STMT-RET in the check pass, so the
; stub never runs at ENTER time (the 48K statement guard; the ERASE and
; CAT stubs rely on the same contract). The 4-byte entry leaves the
; stock 5th byte ($1B06, P-FORMAT's class $0A) untouched.
        ORG P_CLOSE_ROM
        db $08
        db $00
        dw TASKC_STUB_ROM
        ASSERT $ == P_CLOSE_ROM+4
        ASSERT {b $1B06} == $0A      ; P-FORMAT's class byte intact after

; P-FORMAT entry (31KC roadmap 4e): FORMAT is retired and token $D0
; displays as REBOOT -- a bare CLASS-00 statement, no operand.  The
; stock 4-byte entry [$0A][$00][DEFW $1793 CAT-ETC] becomes the 3-byte
; [$00][DEFW stub_reset]; CLASS-00 reads the DEFW through CH_ADD in the
; RUN pass and rets into it with STMT-RET on the machine stack, while
; the CHECK pass never gets there (CHECK-END $1BEE pops STMT-RET, the
; verified erase/cat/TASK_C contract) -- so ENTER only checks a REBOOT
; line; the reset fires on RUN or as a direct command.  stub_reset
; ($075D, the USR 1885 soft reset: di, slot 6 := the bootstrap bank,
; jp rst9) NEVER returns -- the abandoned STMT-RET frame dies with the
; wiped world, which is the point of a reboot.  The leftover stock byte
; at $1B09 ($17, the old DEFW hi) is dead: the offsets table is INDEXED
; (token $D0 - $CE -> $1A48+2), nothing walks entries linearly.
; CHECK-END's trailing-operand check gives `REBOOT 5` the stock
; statement-end report, same as any bare command.
        ORG P_FORMAT_ROM
        db $00
        dw STUB_RESET
        ASSERT $ == P_FORMAT_ROM+3
        ASSERT {b $1B09} == $17      ; the dead old DEFW hi, untouched

; P-SEND entry (31KH roadmap 4g): MOVE is retired and token $D1 is
; SEND.  The stock 6-byte entry [$0A][$2C][$0A][$00][DEFW $1793 CAT-ETC]
; becomes [$08][$2C][$06][$00][DEFW send_stub] -- an EXACT 6-byte fit,
; so the offsets-table byte at $1A4B ($BF) is untouched and the MOVE
; slot does not grow into ERASE's entry at $1B10.  There is no stock
; 3-numeric class (POKE/BEEP/OUT all stop at class-08's two), so the
; chain composes one: CLASS-08 (EXPT-2NUM) parses `<channel>,<value>`,
; the $2C separator class matches and eats the comma, CLASS-06 parses
; `<mask>`, and CLASS-00 jumps to send_stub in the RUN pass (CHECK-END
; pops STMT-RET in the check pass -- the same statement guard every
; keyword stub rides).  `SEND 1,7` dies at ENTER (the $2C class fails
; on the missing comma), `SEND 1,7,8,9` on the trailing junk; all
; comma-separated numerics take full expressions per stock POKE
; semantics.
        ORG P_SEND_ROM
        db $08
        db $2C
        db $06
        db $00
        dw SEND_STUB_ROM
        ASSERT $ == P_SEND_ROM+6
        ASSERT {b $1B10} == $0A      ; ERASE's class byte intact after

; P-RECV (31KH roadmap 4h): NO statement-entry patch.  VERIFY is retired
; and token $D6 is RECV, an EXPRESSION function (`LET v=RECV <ch>`, sc_recv
; via the relay) -- the statement position of $D6 keeps the stock VERIFY
; machinery, the same 4c precedent TASK_N set (token $D3's statement path
; is the stock OPEN # behaviour; only the expression scanner gains the
; token).  The entry bytes at $1AE1 must stay stock for a second reason:
; class-0B entries are TERMINAL (the handler dispatches to SAVE-ETC via
; T_ADDR and never walks its tail -- see the P-CAT note), so MERGE's live
; entry is the single class byte at $1AE2 and BEEP's is $1AE3-$1AE6
; ([08][00][DEFW $03F8]); overwriting any of $1AE2-$1AE6 would break
; live stock keywords.  A bare `RECV` line therefore rides stock VERIFY:
; a name operand without the `d:` prefix dies as report O "Drive# needed"
; in drv_parse, and with one it diverts to ld_tramp exactly like a typed
; VERIFY does today -- display-only rename, zero semantic patch.
        ASSERT {b $1AE1} == $0B      ; VERIFY's class byte stays stock
        ASSERT {b $1AE2} == $0B      ; MERGE's live terminal class byte
        ASSERT {b $1AE3} == $08      ; BEEP's entry starts here
        ASSERT {b $1B10} == $0A      ; (ERASE intact, shared guard)

; taskl_stub (31KE roadmap 4f, 31KG simplification): the TASK_L keyword
; front, 12 bytes in the retired k_slotwit band after erase_stub
; ($07DC-$07EF, scanrefs zero control-flow references -- the k_wpcl
; placement verdict covers it).  TASK_L is a bare CLASS-00 statement
; (the check pass never fires the DEFW, the verified contract), so the
; whole flight reuses the CAT keyword's proven machinery.  31KF tried
; to branch on FLAGS.7 (IY+$01) for at-cursor vs CAT-style listings --
; but that bit is the syntax-check/execute flip (SYNTAX-Z is literally
; BIT 7,(IY+$01)), set for EVERY executed statement, direct or program,
; so standalone TASK_L still printed at the prompt.  PMARK'S CALL:
; JUST COPY CAT.  CL_ALL first, always (pmark's word: the listing
; position is the screen start, never the prompt line the editor
; overwrites), then the plate survivor-cursor cell $5BE1 := the
; task-list sentinel $8000, then cat_tramp's .loop ($05D8) -- which
; pushes its own .cont return word, calls fn 15 and lets .cont print
; the 12-byte-stride chunks exactly like a CAT listing.  k_sys_catl
; routes the $80-cursor to k_catl_taskl; the fill call sets cursor
; lo := 1 and the done call returns count 0, so .cont's ret z lands
; on STMT-RET.  (The TRACE/m5 build routes fn 15 to badid: TASK_L is
; m4-only.)
        ORG TASKL_STUB_ROM
taskl_stub:
        call CL_ALL_ROM           ; the CAT look, always (pmark's call)
        ld hl,$8000                ; the task-list sentinel cursor
        ld ($5BE1),hl
        jp CAT_LOOP_ROM            ; cat_tramp's .loop: shared chunk print
        ASSERT $ <= $07EF
        ASSERT {b $05D8} == $21   ; .loop = LD HL,.cont (pinned)
        ASSERT {b $05D9} == $E7   ; .cont target (pinned, lo)
        ASSERT {b $05DA} == $05   ; .cont target (pinned, hi)

; P-LLIST entry (31KE roadmap 4f): LLIST is retired and token $E1
; displays as TASK_L.  The stock 3-byte entry [$05][DEFW $17F5] (the
; optional-range command class) becomes the 3-byte bare CLASS-00
; [$00][DEFW taskl_stub] -- an EXACT fit, the following entry at
; $1ADF untouched.  `TASK_L 5` dies on the stock statement-end check
; after the listing prints, like any bare command with a trailing
; operand.
        ORG P_LLIST_ROM
        db $00
        dw TASKL_STUB_ROM
        ASSERT $ == P_LLIST_ROM+3
        ASSERT {b $1ADF} == $0B    ; the next entry's class byte intact

; 31HU: the two SAVE-ETC CALL targets inside the LIVE $0605-$0735 syntax
; machinery.  $060E: the stock `CALL $1C8C` (CLASS-0A, the operand parse)
; is redirected to cat_num -- for every T_ADDR except CAT's $35 it jumps
; straight back to the stock $1C8C, so SAVE/LOAD/MERGE/VERIFY are
; byte-for-byte unchanged in behaviour.  $0631: the stock `CALL $2BF1`
; (STK-FETCH, the runtime name fetch) is redirected to drv_parse, which
; STK-FETCHes and then eats the mandatory `d:` prefix BEFORE the
; $0648 10-char truncating copy (stock: 01 0A 00 .. ED B0).
        ORG $060E
        call CAT_NUM_ROM
        ASSERT {b $0611} == $CD     ; the stock `CALL $2530` (SYNTAX-Z)
                                     ; after it stays intact
        ORG $0631
        call DRV_PARSE_ROM
        ASSERT $ == $0634

; ===========================================================================
; Part 2 -- kernel (page 16, viewed at $2000 while the kernel runs)
; ===========================================================================
        MMU 1, PAGE_KERNEL, $2000

; --------------------------- tick flow (§7.1) ------------------------------
k_tick:                              ; entered from k_wpcl (31GB), DI in
                                     ; effect, slot 1 = kernel, full frame
                                     ; pushed by tick_stub
        ; save the outgoing task's SP into TCB[k_cur].sp
        ld a,(k_cur)
        call k_tcbhl
        ld (k_tmp),sp
        ld de,(k_tmp)
        inc hl                       ; -> TCB+2 (saved SP field)
        inc hl
        ld (hl),e
        inc hl
        ld (hl),d

        ; bump the outgoing task's FRAMES at $5C78 (R10/R63: subjective
        ; time; the spec's "$5C46" is wrong, 48K FRAMES = $5C78/$5C79/$5C7A)
        ; review F4a fix (2026-11-16pp): in REC builds the recorder's
        ; earlier emitters (tag7/watch triads) leave slot 2 banked to
        ; the display page, so "the outgoing task's slot 2 still
        ; mapped" no longer holds there -- remap explicitly to the
        ; interrupted task's own page first, or the bump lands on the
        ; visible plate and R10 subjective time breaks silently.
        ld hl,$5C78
        inc (hl)
        jr nz,.fr_done
        inc hl
        inc (hl)
        jr nz,.fr_done
        inc hl
        inc (hl)
.fr_done:
        ; ROM KEYBOARD for the visible task (§7.1 step D2, R63): the
        ; visible task's live system variables are on the display page;
        ; KEYBOARD and everything it calls is lower-half ROM (verified).
        ; 31KN note: BREAK is NOT raised here -- the stock D Break test
        ; lives in the task's own statement loop (the STMT-RET band:
        ; raise site $1B7B, RST 08 / DEFB), so a blocked visible task
        ; simply parks through this call no matter what keys are held
        nextreg $52, PAGE_DISPLAY
        ld iy,$5C3A
        call $02BF

        ; 31FK: the 31FJ FIRST-WILD-LANDING latch is RETIRED -- it
        ; delivered its verdict (042258: pc $5C01 sp $FF40 = KSTATE
        ; executed as code off an empty stack) and its job is now done
        ; BY ENFORCEMENT, not observation: the RESUME GUARD below the
        ; pick validates the landing word of every picked task and
        ; refuses hi >= $40 -- the first wild landing now WRITES k_iw
        ; itself (the death marker) and the walker is reaped.  The
        ; k_iw mirror is RETIRED (31GZ): the latch write stays as
        ; guard state, nothing paints it to screen anymore.

        ; 31EE RETIRED (31GB): the rotating [S_POSN line, DF_SZ]
        ; history paint is removed -- its verdict was delivered
        ; (041741/041752: the print-state growth class, PO-SCR-4A's
        ; lower-screen expansion pair against page 10), and the 30
        ; bytes fund the 31GB wild-park PC latch's kernel-side mirror.
        ; Cells $40A6/$40A7 now hold their last stale paint; the
        ; banddump 31EE decode is void from this build on.

        ; 31EG TCB strip: paint EVERY task's TCB PAGES[0] (its slot-2
        ; page) into cells $40B0-$40BF (row 5 line 0 cols 16-31) every
        ; tick, unconditionally, plus k_visible -> $40AE and k_cur ->
        ; $40AF (cols 14-15).  The 041752 verdict: page 10's
        ; [S_POSN line, DF_SZ] grew by PO-SCR-4A's lower-screen
        ; expansion pair (DF_SZ++ then S_POSN_hi++) DURING the
        ; runner's runway, 4+ ticks before the crash print, and the
        ; print then failed PO-SCR's wrap check 2 < DF_SZ=3 -- the
        ; growth ran against page 10 from a context that is not the
        ; runner's own print.  The fork: if any NON-visible task's
        ; PAGES[0] reads PAGE_DISPLAY, its slices run their ROM sysvar
        ; writes against the visible plate (the TCB corruption, the
        ; stale-param re-entry's k_do_switch write) -- the writer is
        ; that task.  A clean strip points at a direct nextreg-$52
        ; bank instead (the syscall-exit emission class).  Painted
        ; per tick, the strip also catches transients (the 00/00
        ; tick).
        ; 31GZ (guard-cleanup step 6 of 6 -- FINAL): THE DEBUG PIXELS
        ; ARE RETIRED.  Gone from the tick: the 31EG TCB strip
        ; (k_visible/k_cur + every task's PAGES[0] -> $40AE-$40BF),
        ; the 31EH SP strip (-> $40C0-$40DF), the 31EI k_iw mirror
        ; (-> $40E0-$40E7), the 31EJ/31ER raise-latch mirror (the
        ; 28-byte $0890 ldir -> $40E8-$4103; its writer died at
        ; 31GX) and the 31EK refused-counter paint (-> $4104; its
        ; writer died at 31GU).  The kernel paints NOTHING per tick
        ; anymore; the info x=16 witness (.dump) retired with the rest
        ; of the hunt-era selectors at 31HQ,
        ; and the 31FK resume guard below keeps its k_iw latch WRITE
        ; (state only, no on-screen mirror).  banddump.py's band
        ; decodes are void from this build on.

        ; wake IPC-blocked tasks whose channel fired (§M4 IPC); must run
        ; before k_pick so a woken task is READY in this same round
        call k_ipc_wake

        ; SPAWN_RUN completion: load+autorun a newborn once it sits at its
        ; prompt (before slots 2-7 are remapped, slot 5 is free scratch)
        call k_spawn_check

        ; 31HY (roadmap 2a): the DRIVE-button screen round-robin.  Poll
        ; NextReg $10 bit 1 (the raw button level; its NMI side is
        ; disabled at boot via $06), 2-tick confirm, fire ONCE per press
        ; on the confirming tick.  Context: the outgoing task is parked
        ; and fully saved, and k_do_switch works purely on TCBs + the
        ; two private plates via scratch slots 5/6 -- the syscall exit's
        ; slot-2 fixup is NOT needed here because the resume path below
        ; remaps slots 2-7 from the picked task's TCB, and k_do_switch
        ; already wrote the correct PAGES[0] for both switch parties.
        ; READY or BLOCKED targets (roadmap 2b: a blocked task's parked
        ; plate is safe to show -- it is a copy, the button always lets
        ; the user take the screen back, and a wake while visible simply
        ; resumes it on screen; the syscall switch (USR 1274) keeps its
        ; stricter READY-only rule); no other candidate = a silent
        ; no-op.  Clobbers AF/BC/DE/HL.
        ; 10b (31KN): PAUSED targets too -- the button shows a paused
        ; task's parked plate the same way as a blocked one; the task
        ; stays PAUSED (k_pick only resumes READY tasks) and a resume
        ; while it is visible follows the proven wake-while-visible
        ; path.  The syscall switch (USR 1274 / TASK_C,4) keeps its
        ; READY-only rule.
        IFNDEF NMT_TRACE
        ld bc,$243B
        ld a,$10
        out (c),a                    ; select NextReg $10
        ld b,$25                     ; BC = $253B, the data port
        in a,(c)                     ; bit 1 = DRIVE held
        bit 1,a
        jp z,.brel
        ld a,(k_dbtn)
        inc a
        cp 3
        jp nc,.bdone                  ; already fired this press: no repeat
        ld (k_dbtn),a                ; streak: 1 = first tick, 2 = confirm
        sub 2
        jp nz,.bdone                  ; first held tick: wait for confirm
.bfire: ; 31JQ: an ACTIVE FLASH BLOCKS THE BUTTON COMPLETELY -- no
        ; mid-flash switching, so the corner can never be sampled or
        ; restored while a flash is mid-air. The press is swallowed
        ; whole: cap the streak at 3 so it cannot fire the instant
        ; the flash expires either (release resets the streak).
        ld a,(k_cidcnt)
        or a
        jp z,.bgo
        ld a,3
        ld (k_dbtn),a
        jp .bdone
.bgo:   ; round-robin: the NEXT READY-or-BLOCKED task from k_visible
        ld a,(k_visible)
        ld c,a
        ld b,15
.bscan: inc c
        ld a,c
        and 15
        ld c,a
        push bc
        call k_tcbhl
        pop bc
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_READY
        jr z,.bhit
        cp STATE_BLOCKED
        jr z,.bhit
        cp STATE_PAUSED               ; 10b: paused screens reachable
        jr z,.bhit
        djnz .bscan
        jr .bdone                     ; nothing else to show: stay
.bhit:  ld a,c
        call k_do_switch              ; the plate swap + TCB updates
        ; 2c (31JQ): flash the newly visible task's id in the lower
        ; right corner for 0.5 s (25 ticks). The .bfire gate above
        ; guarantees no flash can be active here, so no unflash of
        ; the old screen is needed -- the only mid-flash screen change
        ; left is a syscall switch (USR 1274), and k_cid_tick heals
        ; that via the plate restore in k_cid_unflash.
        ld a,(k_visible)
        ld (k_cid),a
        call k_cid_save
        ld a,25
        ld (k_cidcnt),a
        call k_cid_paint
        jp .bdone                    ; NOT through .brel: k_dbtn must stay
                                     ; 2 (held) so the press cannot repeat
        ENDIF
.brel:  xor a
        ld (k_dbtn),a
.bdone:
        ; 2c: the id-flash countdown. Slot 2 is still the display page
        ; here (the incoming task's slot-2 remap happens later, in the
        ; resume path); with no flash armed (k_cidcnt = 0) this is 5
        ; bytes of idle cost per tick.
        ld a,(k_cidcnt)
        or a
        call nz,k_cid_tick
        ; pick the next READY task (§7: round-robin over the TCB table)
k_picked:
        call k_pick
        ld a,b
        ld (k_cur),a
        ; 31FK THE RESUME GUARD: never RETI into plate RAM. Every
        ; legal landing word [saved SP+22] is executable space: the
        ; ROM/stub windows and the kernel bank together cover
        ; $0000-$3FFF (hi < $40) and the syscall park word is $2D2B
        ; (hi $2D) -- so hi < $40 is the exact legal/illegal line. A
        ;; word with hi >= $40 resumes the task into its own plate
        ; DATA: the 042258 crash class (the child landed at $5C01 =
        ; KSTATE+1 with an empty stack, executed the whole sysvar
        ; band as code, entered the ROM cold-init chain and re-booted
        ;; its plate -- the key-eating freeze). The guard reaps the
        ;; walker through k_reap (the exact kill-syscall cleanup:
        ; state, IPC bits, pages, TCB), latches the refused landing
        ; into k_iw (the mirror paints it at $40E0 every tick = the
        ; on-screen death marker, banddump's "entry r7 l0" decode
        ; stays valid) and re-picks. Known limit (31FK v1): a reaped
        ;; task that owned the display is not do_switched -- page 10
        ; keeps showing its last frame (static, no scribble: page 10
        ; is a copy); the crash-at-hand never hits this (the walker is
        ; never the visible task). The k_iw latch write stays (guard
        ; state); its on-screen paint is RETIRED (31GZ). If NOTHING
        ;; is left resumable the
        ; pick fallback can return a FREE TCB: rst9 = the clean
        ;; self-healing soft reset (wipe + task 0 re-boot) -- never a
        ; silent freeze.
        IFNDEF NMT_TRACE
        ld a,b
        call k_tcbhl
        ld (k_tmp),hl               ; k_tmp = the TCB base (31FL: was
                                    ; stored AFTER the STATE step -- the
                                    ; off-by-22 made the guard read the
                                    ; wrong page/SP and it never fired,
                                    ; 042337)
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        or a
        jr nz,.gchk
        jp rst9                     ; nothing resumable: clean reboot
.gchk:  ld hl,(k_tmp)               ; back to the TCB base
        ld de,TCB_PAGES+5
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50,a  ; slot 5 := its stack page
        ld hl,(k_tmp)
        ld de,TCB_SP
        add hl,de
        ld a,(hl)
        ld e,a
        inc hl
        ld a,(hl)
        ld d,a                      ; DE = saved SP
        push de
        ; 31GA: the parked-SP band (the kernel's own 31EH rule: a parked
        ; task's legal SP sits at $E000-$FFFF). Without this check the
        ; landing test below is self-referential for a wild parked SP:
        ; SP+22 lands outside the stack page, the scratch-view offset
        ; (SCRATCH_ADR-$E000) wraps the read into a foreign window, the
        ; byte looks legal (hi < $40) and the walker RESUMES ON ITS OWN
        ; DATA BAND -- 051408: the victim parked at $8ABC, latched in
        ; the 31EH strip, resumed wild and scattered its stack through
        ; the plate. Refuse exactly like a wild landing (shared refusal
        ; below): the marker word $0000 uniquely names the wild-SP
        ; class -- a refused landing is always >= $4000, so the r7
        ; decode reads [0000][SP][FF].
        ld a,d
        cp $E0
        jr c,.gwsp
        push de
        ld hl,22
        add hl,de
        ld de,SCRATCH_ADR-$E000
        add hl,de                   ; HL = view of the [SP+22] word
        ld a,(hl)
        ld c,a
        inc hl
        ld a,(hl)
        ld b,a                      ; BC = the landing word
        ld a,b
        cp $40
        jr c,.gok                   ; ROM window / kernel / park: legal
        jr .gref                    ; the wild landing: refuse below
.gwsp:  ld bc,$0000                 ; the $0000 word: the wild-SP class
.gref:  ld (k_iw),bc                ; the refused landing: the marker
        pop de
        ld (k_iw+2),de              ; the SP it would have resumed at
        ld a,$FF
        ld (k_iw+4),a               ; the flag (per boot, sticky)
        ld a,(k_cur)
        ld c,a
        call k_reap                 ; the kill-syscall cleanup, tick-side
        jp k_picked                 ; re-pick without the walker
.gok:   pop de
        ENDIF
        ld a,(k_cur)

        ; 31DU: restore the shared trap entry before every resume. The
        ; 48K ROM's FP dummy stack (SKIP-CONS/STK-ZEROS, PC $33E0/$33F4)
        ; stacks discarded constants over $0000-$0004 -- THE KERNEL'S
        ; OWN RST-$00 TRAP ENTRY (slot 0 = the patched ROM page 12,
        ; never remapped, writable, shared by every task). The factory
        ; restores the pattern at each birth; nothing governed it at
        ; runtime, so every task's number evaluations poisoned the
        ; entry and any wild landing at $0000 ran the stacked garbage
        ; as code (the 1918 class, the buzzer/spray/hard-crash runs).
        ld hl,$0000
        ld (hl),$F3
        inc hl
        ld (hl),$AF
        inc hl
        ld (hl),$11
        inc hl
        ld (hl),$FF
        inc hl
        ld (hl),$FF

        ; map the incoming task's private slots 2-7 (R16)
        call k_tcbhl
        ld de,TCB_PAGES
        add hl,de
        ld a,(hl) : inc hl : nextreg $52,a
        ld a,(hl) : inc hl : nextreg $53,a
        ld a,(hl) : inc hl : nextreg $54,a
        ld a,(hl) : inc hl : nextreg $55,a
        ld a,(hl) : inc hl : nextreg $56,a
        ld a,(hl) : inc hl : nextreg $57,a
        ld de,TCB_SP-30
        add hl,de                    ; HL = TCB+2
        ld a,(hl)
        ld (k_res_sp),a
        inc hl
        ld a,(hl)
        ld (k_res_sp+1),a
        ld sp,(k_res_sp)
        jp K_RESUME_ROM               ; finish from the always-mapped slot 0

; ---------------- octal recorder (NMT_REC, 2026-11-16) -------------------
; Writes ONLY into the shared display page's attribute file; digit in
; the PAPER field, ink = black, no flash/bright.  The screen's rows
; 22-23 belong to the BASIC editor and are never touched.  Two fixed
; areas: the RING (rows 0-14 = 480 cells = 160 bytes, oldest first)
; and the TRAP HOME (rows 15-21), where the [9] freeze dump always
; lands in the same cells.  Decode with tools/recdump_png.py.

; ---------------- round-robin scheduler (§7, R11) --------------------------
; B = chosen task id; equal to k_cur when no other task is ready
; Grace window (hardware experiment, 2026-11-13): a freshly created task
; runs SOLO for k_gracet ticks (~2 s) -- round-robin is suspended --
; so its ROM cold start is never interrupted by preemption. This rules
; in/out the "interrupted init" corruption theory: if the post-create
; chaos still appears, the fault is in the syscall/exit path, not in
; the new task's start-up. Soloing is safe for any Ready task: FRAMES
; and per-tick keyboard service are unaffected.
k_pick:
.rr:    ld a,(k_cur)
        inc a
        and 15
        ld b,a
        ld c,16
.l:     ld a,b
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_READY
        ret z
        inc b
        ld a,b : and 15 : ld b,a
        dec c
        jr nz,.l
        ld a,(k_cur)                 ; nothing else READY: stay on cur
        ld b,a
        ret

; ---------------- page allocator (§4.1, R47, R51) --------------------------
; k_bitmap: 1 bit per page (0-95), set = used. Pool: {11, 20-95}; pages
; 0-9 are NOT handed out: they're the only pool pages never exercised on
; real hardware in M0/M1, and real-machine symptoms after TASK_CREATE point
; straight at the first task using them. Page 11 and pages >=20 are the
; hardware-proven family from M0/M1. Cost: 12 tasks on stock 1 MB, still
; within the 16-TCB cap.
k_alloc_init:
        ld hl,k_bitmap
        ld b,MAX_PAGE/8
        ld a,$FF
.z:     ld (hl),a
        inc hl
        djnz .z
        xor a                        ; page 0
.p:     cp 11                        ; page 11 free
        jr z,.free
        cp 20                        ; pages >= 20 free
        jr nc,.free
        jr .next
.free:  push af
        call k_free_page
        pop af
.next:  inc a
        cp MAX_PAGE
        jr nz,.p
        ret

; A = first free page (marked used), CF = 0; CF = 1 if the pool is empty
; M2 hardening: a page is only handed out when BOTH the bitmap says free
; AND no TCB claims it.  On real hardware the bitmap has been observed
; with a wrongly-clear bit (page 23 double-allocated to a typed-created
; task while task 0 still ran on it -- corrupting task 0's program and
; derailing the machine).  The TCB cross-check makes the allocator
; immune to that class of scribbles: a claimed page is quietly skipped
; and the next free page is used instead.
k_alloc_page:
        ld c,0                       ; candidate page
.pg:    ld a,c
        cp MAX_PAGE
        jr nc,.none
        push bc
        call k_pgfree
        pop bc
        jr nc,.nextc                 ; bitmap says used
        ld a,c
        push bc
        call k_page_claimed
        pop bc
        jr c,.nextc                  ; a TCB still claims it: skip
        ld a,c
        push bc
        call k_markpage
        pop bc
        ld a,c                       ; CF = 0 from the cp below (A < 96)
        or a
        ret
.nextc: inc c
        jr .pg
.none:  scf
        ret

; A = page; CF = 1 if the bitmap bit is CLEAR (page free)
k_pgfree:
        ld c,a
        and 7
        ld b,a
        ld a,1
        jr z,.m
.mk:    rlca
        djnz .mk
.m:     ld b,a                       ; B = 1<<bit
        ld a,c
        rrca : rrca : rrca           ; page/8
        and 31
        ld e,a
        ld d,0
        ld hl,k_bitmap
        add hl,de
        ld a,(hl)
        and b
        scf
        ret z                        ; bit clear -> CF = 1 = free
        or a                         ; bit set -> CF = 0 = used
        ret

; A = page; sets the bitmap bit (mark used)
k_markpage:
        ld c,a
        and 7
        ld b,a
        ld a,1
        jr z,.m
.mk:    rlca
        djnz .mk
.m:     ld b,a
        ld a,c
        rrca : rrca : rrca
        and 31
        ld e,a
        ld d,0
        ld hl,k_bitmap
        add hl,de
        ld a,(hl)
        or b
        ld (hl),a
        ret

; A = page; CF = 1 if ANY of the 16 TCBs lists the page among its owned
; slots (pages at TCB+24..+29, pads at +30/+31 and the private page at
; +32 -- a 9-byte window from +24, checked for ALL TCBs including free
; ones, so stale fields of a reclaimed TCB also veto).
; Clobbers AF,BC,DE,HL.
k_page_claimed:
        push bc
        ld b,a                       ; B = page
        ld hl,KTCB+TCB_PAGES
        ld d,16
.task:  ld c,9
.slot:  ld a,(hl)
        cp b
        jr z,.hit
        inc hl
        dec c
        jr nz,.slot
        ld a,l                       ; step to next TCB's window
        add a,TCB_SIZE-9
        ld l,a
        ld a,h
        adc a,0
        ld h,a
        dec d
        jr nz,.task
        or a                         ; CF = 0: unclaimed
        pop bc
        ret
.hit:   scf
        pop bc
        ret
.find:  ld a,(hl)
        ld e,0                       ; bit index within the byte
        ld b,8
.bit:   rrca                          ; CF = current bit (0 = free)
        jr nc,.gotbit
        inc e
        djnz .bit
.gotbit:                              ; E = free bit index; set it
        ld a,e
        or a                         ; Z iff E = 0
        ld a,1
        jr z,.mkdone                 ; E=0: mask stays $01
        ld b,e
.mkmask: rlca
        djnz .mkmask                 ; A = 1<<E (exactly E rotations)
.mkdone:
        or (hl)
        ld (hl),a
        ld a,c
        add a,e                      ; A = page (max 95: carry impossible)
        ret                          ; CF = 0
.none:  scf
        ret

; A = page to mark free
k_free_page:
        ld c,a                       ; page
        and 7
        ld b,a                       ; bit index
        ld a,b
        or a                         ; Z iff index = 0
        ld a,1
        jr z,.mkdone                 ; index 0: mask stays $01
.mk:    rlca
        djnz .mk                     ; A = 1<<bit (exactly index rotations)
.mkdone:
        cpl                          ; free mask
        ld b,a
        ld a,c
        rrca : rrca : rrca           ; page/8
        and 31
        ld e,a
        ld d,0
        ld hl,k_bitmap
        add hl,de                    ; HL = &bitmap[page/8]
        ld a,(hl)
        and b
        ld (hl),a
        ret

; ---------------- task factory (R32) ---------------------------------------
; Used by the dispatcher (TASK_CREATE) and by the bootstrap (task 0).
; Everything runs with DI already in effect and the caller's map active;
; the slot-5 scratch window is used for page writes and is restored by
; the caller (dispatcher exit / bootstrap final mapping).
; out: A = new task id, CF = 0; CF = 1 = no TCB or no pages (and in that
;      case nothing at all was leaked: allocated pages freed again, R51)
k_task_new:
        ; --- a free TCB id ---
        ld hl,KTCB+TCB_STATE
        ld c,0
        ld b,16
.id:    ld a,(hl)
        or a
        jr z,.idok
        ld de,TCB_SIZE
        add hl,de
        inc c
        djnz .id
        scf                          ; 16 tasks already exist
        ret
.idok:  ld a,c
        ld (k_newid),a
        ld de,-TCB_STATE
        add hl,de                    ; HL = TCB base
        ld (k_newtcb),hl
        ; birth stamp for the trip deferral (2026-11-16g): the
        ; sampler films every tick, but the trip must not kill the
        ; newborn on its very first strike -- defer the freeze for
        ; the first 8 ticks after a birth so the ring records the
        ; newborn's interior, several consecutive slices of it
        ; 2026-11-16h REGRESSION FIX: this stamp used "ld hl,r_tick"
        ; and silently destroyed HL -- the factory's TCB base.  The
        ; pages loop below then wrote the six allocated pages into
        ; the recorder variables at $2898 instead of TCB+24, so every
        ; newborn's page fields stayed zero: the zero-fill loop read
        ; page 0, the 8K LDIR smashed the (page-0) stack, the tail
        ; pops loaded zeros and djnz wrapped B to $FF -- an eternal
        ; loop mapping garbage bytes into the scratch window.  The
        ; stamp is now HL-free.
        ; --- allocate the 6 private pages into TCB+24.. (+2 pad) ---
        ld de,TCB_PAGES
        add hl,de
        ld b,6
.pages: push bc
        push hl
        call k_alloc_page
        pop hl
        pop bc
        jp c,.roll                    ; (jp: the grace code moved .roll
                                     ; beyond jr range)
        ld (hl),a
        inc hl
        djnz .pages
        xor a
        ld (hl),a                    ; +30 pad
        inc hl
        ld (hl),a                    ; +31 pad
        ; --- zero-fill all 6 pages (deterministic start, R57 discipline)--
        ; the slot-2 page plus the private pages the task will own; the
        ; ROM cold start rewrites screen attrs/system vars itself
        ld hl,(k_newtcb)
        ld de,TCB_PAGES
        add hl,de
        ld b,6
.zero:  push bc
        push hl
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50, a
        ld hl,SCRATCH_ADR
        xor a
        ld (hl),a
        ld de,SCRATCH_ADR+1
        ld bc,$1FFF
        ldir
        pop hl
        pop bc
        inc hl
        djnz .zero
        ; --- fabricated startup context at the slot-7 page, offset $1F28 --
        ld hl,(k_newtcb)
        ld de,TCB_PAGES+5            ; slot-7 page field
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50, a
        ld hl,tsk_ctx                ; lives in kernel data (see below)
        ld de,SCRATCH_ADR+$1F28
        ld bc,TASK_CTX_LEN
        ldir
        ; report frame (2026-11-16p, retuned 31GM): plant the word at $FF56
        ; that the ERR_SP seed points at -- the top page below the context is
        ; factory-zero, and a RET through it would fire a cold restart
        ; loop.  31GM: the planted word is now $107F, MAIN-1's own
        ; command-level error continuation -- the exact word the stock
        ; command loop stages at $0F34 before every command (push $107F,
        ; ERR_SP := SP).  The old $16C5 (MAIN-4) made every report
        ; "return into the interpreter": the statement died silently and
        ; the program continued -- the swallowed-error semantics that
        ; hid the 280 out-of-range POKE for the whole hunt (31GK:
        ; GENERIC -- any range error in the child vanished).  $107F
        ; gives stock semantics instead: the report is printed on the
        ; task's plate and the program STOPS at the prompt, task alive.
        ; $FF56 itself is push-safe: SP starts at $FF56 and pushes land
        ; below it, so the planted word survives the task's whole stack
        ; churn; the 31GP k_errw raise-time staging re-plants this word
        ; and points ERR_SP here on every report a RUNNING program
        ; raises (the pre-run 31GM fixup arm proved futile -- the
        ; child's last command cycle overwrites it, witness 061226:
        ; ERR_SP=$FF4F holding STMT-RET at the raise).
        ; 31GP: the planted word is now $0F2C (the stock command-cycle
        ; ENTRY), not $107F (MAIN-1): MAIN-1 with FLAGS2.4 clear (the
        ; auto-run child never touched the editor) takes the quiet path
        ; and RETs into the word BELOW the fate word -- on a newborn
        ; that is the fabricated-context bytes, i.e. garbage (the
        ; 061240/061254 reboot class).  $0F2C re-stages a REAL cycle
        ; frame on the live stack before the report/prompt service,
        ; so no below-word is ever consumed.  The safety word at
        ; $FF58 = $0F2C mirrors the k_errw staging.
        ; 31GR: the planted word is now $1303 (MAIN-2's stock error
        ; path: HALT a frame -> the report print with its own $0D6E
        ; lower-screen prep -> JP $12AC = the prompt loop) -- $0F2C
        ; turned out to be the keyboard editor, not a report service
        ; (the 061312 verdict).  The safety word mirrors it.
        ld hl,$1303
        ld (SCRATCH_ADR+$1F56),hl
        ld (SCRATCH_ADR+$1F58),hl
        ; --- visibility byte $5B10 := 0 in the private slot-2 page (R59) --
        ld hl,(k_newtcb)
        ld de,TCB_PAGES
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50, a
        xor a
        ld (SCRATCH_ADR+VIS_BYTE_OFF),a
        ; --- seed the newborn's private ERR_SP ($5C3D) and RAMTOP
        ; ($5CB2) while the slot-2 page still sits in the scratch
        ; window (view offsets $1C3D / $1CB2).  The ROM error route
        ; reinstates SP from ERR_SP before the child's interpreter
        ; has initialized any sysvar; on the zero-filled page ERROR-3
        ; ($0058 LD SP,($5C3D)) loads SP=$0000 and every later PUSH
        ; wraps $FFFF->$0000, ploughing the whole 64K view through
        ; both ROM windows (2026-11-16: $0038 hit with SP=0 in the
        ; child's slot map).  UPGRADE (2026-11-16p, freeze evidence
        ; 1812-4/1813-3): the first ERR_SP seed ($FF28, the consumed
        ; context area) had NO frame at it -- the ROM stages real
        ; frames ONLY in line-input/EDIT/INPUT paths ($0F34/$1134/
        ; $1EE7/$1EFA/$1F2E/$2144; nothing in the boot path), so any
        ; report that fires before those runs was spinning on dead
        ; ground and its RET flew into garbage ($5CB4-class freezes,
        ; the typed child's perpetual $0053/$0058 churn).  The new seed
        ; is $FF56 = RAMTOP-1, the value the ROM's own SET-STACK lands
        ; SP on ("SP = RAMTOP-1", spectrum-boot-explained): after boot
        ; a report-restore lands on the task's REAL working stack, and
        ; before boot it lands on the frame word planted below. ---
        ld hl,$FF56
        ld (SCRATCH_ADR+$1C3D),hl    ; ERR_SP := $FF56
        ld hl,$FF57
        ld (SCRATCH_ADR+$1CB2),hl    ; RAMTOP := $FF57
        ; --- TCB fields: state / flags / saved SP ---
        ld hl,(k_newtcb)
        ld de,TCB_STATE
        add hl,de
        ld (hl),STATE_READY
        inc hl
        ld (hl),0                    ; flags: not visible
        ld hl,(k_newtcb)
        ld de,TCB_SP
        add hl,de
        ld de,Task_CTX_SP
        ld (hl),e
        inc hl
        ld (hl),d
        ; --- private slot-2 page record (TCB+32, R7: kept even while
        ; visible; the §9 switch machinery saves/restores through it) ---
        ld hl,(k_newtcb)
        ld de,TCB_PAGES
        add hl,de
        ld b,(hl)                 ; B = first page = private slot-2 page
        ld hl,(k_newtcb)
        ld de,TCB_PRIVPG
        add hl,de
        ld (hl),b
        ; --- cold-start vector restore (2026-11-17, root cause closed):
        ; page $0C $0000-$0004 := F3 AF 11 FF FF before every birth.
        ; The stock 48K ROM's SKIP-CONS ($33F7) stacks unwanted fp
        ; constants on a dummy calculator stack at DE=$0000 -- "in
        ; the first five bytes of ROM" (the ROM's own comment).  On a
        ; real Spectrum those stores fall into read-only ROM and
        ; vanish; here the ROM image is writable RAM pages 12/13, so
        ; any task evaluating a BASIC number (INT-TO-FP, E-LINE-NO,
        ; stk-ten -- e.g. the "1264" of LET t=USR 1264) leaves the
        ; last discarded constant's five bytes over the shared entry
        ; code (captures: FORM-EXP store PC=$33E0, STK-ZEROS store
        ; PC=$33F4; the 1918 traces then ran the stacked pi-literal
        ; 81 49 0F DA A2 as code).  Boot children are born before any
        ; BASIC expression runs and always booted clean; typed
        ; children inherited the poison from their first slice.  The
        ; ROM keeps doing exactly what it always did -- the factory
        ; instead guarantees every newborn a clean entry vector.
        ; Slot 0 is the one window never remapped, so plain stores
        ; write page 12 whatever the caller's map said.  Five stores,
        ; no LDIR: the source bytes to copy would be the very bytes
        ; that are (possibly) dirty.
        ld hl,$0000
        ld (hl),$F3
        inc hl
        ld (hl),$AF
        inc hl
        ld (hl),$11
        inc hl
        ld (hl),$FF
        inc hl
        ld (hl),$FF
        ; grace window (expt 2, 2026-11-14, diag builds only): re-armed
        ; here as the stagger driver for the 10-at-boot experiment --
        ; the factory arms the newborn's solo latch for GRACE_TICKS
        ; (~0.2 s); when k_pick expires it the next kernel-spawned task
        ; is born, whose factory call re-arms the latch again. Plain
        ; builds keep the window fully disabled (pure RR from the
        ; first tick, as expt 1).
        ld a,(k_newid)
        or a                         ; CF = 0
        ret
.roll:                                 ; R51: free what was taken so far
        ld a,6
        sub b                        ; A = pages already stored
        ld b,a
        jr z,.rolled
.rl:    dec hl
        ld a,(hl)
        push hl
        push bc
        call k_free_page
        pop bc
        pop hl
        djnz .rl
.rolled: scf
        ret

; per-function syscall entry points (hardening 2026-11-14): the USR stubs
; gave their LD A,fn byte to DI (closing the stub's EI window over the
; $51 bank swap -- see stub_create).  The function number is loaded here,
; in kernel space, after the stub hoarded the caller's AF; entering
; k_dispatcher with A = fn is an unchanged contract, and slot 1 already
; holds the kernel page on entry.
; 31CA: the twelve per-function thunks below jump straight into the
; dispatcher a few bytes ahead -- `jr` does the same job in 2 bytes
; (the page was exactly full and the 31CA crossing sentinel needed
; 5; these 12 conversions fund the sentinel and leave 7 spare).
k_disp_create:
        ld a,FN_TASK_CREATE
        jr k_dispatcher
k_disp_switch:
        ld a,FN_TASK_SWITCH_VISIBLE
        jr k_dispatcher
k_disp_kill:
        ld a,FN_TASK_KILL
        jr k_dispatcher
k_disp_info:
        ld a,FN_TASK_INFO
        jr k_dispatcher
k_disp_pause:
        ld a,FN_TASK_PAUSE
        jr k_dispatcher
k_disp_resume:
        ld a,FN_TASK_RESUME
        jr k_dispatcher
k_disp_spawn:
        ld a,FN_SPAWN_RUN
        jr k_dispatcher
k_disp_save:
        ld a,FN_SAVE_BAS
        jr k_dispatcher
k_disp_cat:
        ld a,FN_CAT_TAP
        jr k_dispatcher
k_disp_erase:
        ld a,FN_ERASE
        jr k_dispatcher
k_disp_load:
        ld a,FN_LOAD_BAS
        jr k_dispatcher
k_disp_publish:
        ld a,FN_IPC_PUBLISH
        jr k_dispatcher
k_disp_read:
        ld a,FN_IPC_READ
        jr k_dispatcher

; ---------------- syscall dispatcher (§12, R65) ---------------------------
; Entered from a per-function thunk (k_disp_* -- the USR stubs no longer
; carry the fn byte) with: A = function number, the caller's AF
; already pushed by the stub, the caller's map active, SP = caller's.
k_dispatcher:
        di                           ; M2: syscalls are uninterruptible
        ; 31DU: same trap-entry restore at the syscall boundary -- a
        ; task's own number scan poisons $0000-$0004 mid-slice; this
        ; bounds the exposure to within one slice
        ld hl,$0000
        ld (hl),$F3
        inc hl
        ld (hl),$AF
        inc hl
        ld (hl),$11
        inc hl
        ld (hl),$FF
        inc hl
        ld (hl),$FF
        ld (k_tmp),sp                ; entry SP first: clobbers nothing
        push bc
        push de
        push hl
        ex af,af'
        push af
        ex af,af'
        exx
        push bc
        push de
        push hl
        exx
        push ix
        push iy
        cp FN_TASK_CREATE
        jr z,k_sys_create
        cp FN_TASK_SWITCH_VISIBLE
        jr z,k_sys_switch
        cp FN_TASK_KILL
        jp z,k_sys_kill              ; (long reach: past k_do_switch)
        cp FN_TASK_INFO
        IFDEF NMT_TRACE
        jp z,k_sys_badid            ; TRACE: info probes replaced by k_trace
        ELSE
        jp z,k_sys_info
        ENDIF
        cp FN_TASK_PAUSE
        jp z,k_sys_pause
        cp FN_TASK_RESUME
        jp z,k_sys_resume
        cp FN_IPC_PUBLISH
        IFDEF NMT_TRACE
        jp z,k_sys_badid
        ELSE
        jp z,k_sys_publish
        ENDIF
        cp FN_IPC_READ
        IFDEF NMT_TRACE
        jp z,k_sys_badid
        ELSE
        jp z,k_sys_read
        ENDIF
        cp FN_SPAWN_RUN
        jp z,k_sys_spawn
        cp FN_SAVE_BAS
        jp z,k_sys_save
        cp FN_LOAD_BAS
        jp z,k_sys_load
        cp FN_CAT_TAP
        IFDEF NMT_TRACE
        jp z,k_sys_badid            ; TRACE: CAT is stripped (the root
        ELSE                       ; walk supersedes it)
        jp z,k_sys_cat
        ENDIF
        cp FN_CAT_LIST
        IFDEF NMT_TRACE
        jp z,k_sys_badid
        ELSE
        jp z,k_sys_catl
        ENDIF
        cp FN_ERASE
        jp z,k_sys_erase
        cp FN_TASK_CONTROL
        jp z,k_sys_taskctl
        ld a,ERR_NOSYS
        jr k_sys_fail

k_sys_create:
        call k_task_new
        jr c,.err
        ld b,0
        ld c,a                       ; BC = new id
        ld (k_ret),bc
        xor a
        ld (k_err),a
        jp k_sys_exit
.err:   ld a,ERR_NORES
        jr k_sys_fail

k_sys_fail:                          ; A = error code -> BC=$FF00|code, CF, A
        ld (k_err),a
        ld (k_lasterr),a             ; sticky: readable via INFO x=7
        ld h,$FF
        ld l,a
        ld (k_ret),hl
        jp k_sys_exit

; TASK_SWITCH_VISIBLE -- parameter: id at $5B00 (caller's slot 2, §12)
k_sys_switch:
        IFDEF NMT_TRACE
        ld a,ERR_NOSYS                ; multitask syscalls are removed in
        jp k_sys_fail                 ; the TRACE variant (kernel page space)
        ELSE
        ; API semantics (2026-11-17): the poked parameter block is
        ; honoured again.  A value of 0-15 switches to exactly that
        ; task (ERR_BADST if it does not exist; a already-visible
        ; target is a no-op success); $FF keeps the M2 experiment's
        ; bare round-robin switch (scan from k_visible).  The poked
        ; value lives in the CALLER's live slot 2 -- with the M2
        ; isolation-experiment contract the block was ignored, so
        ; every workflow that previously called USR 1274 bare must
        ; now POKE 23296,255 first.  Returns BC = new visible task id;
        ; $FFxx + error if the poked target is out of range / absent.
        ld a,($5B00)
        cp $FF
        jr z,.rr                    ; 255: the round-robin switch
        cp 16
        jr nc,k_sys_badid
        ld c,a
        ld a,c
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_READY
        jr nz,k_sys_badst           ; the target does not exist
        ld a,c
        call k_do_switch            ; no-op if already that target
        xor a
        ld (k_err),a
        ld a,(k_visible)
        ld h,0
        ld l,a
        ld (k_ret),hl
        jp k_sys_exit
.rr:    ; round-robin: switch to the NEXT ready task from k_visible
        ld a,(k_visible)
        ld c,a
        ld b,15                       ; 15 candidate ids
.scan:  inc c
        ld a,c
        and 15
        ld c,a
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_READY
        jr z,.found
        djnz .scan
.noshow:
        ld a,ERR_BADST               ; nothing else to show
        jr k_sys_fail
.found: ld a,c
        call k_do_switch             ; no-op if already that target
        xor a
        ld (k_err),a
        ld a,(k_visible)
        ld h,0
        ld l,a
        ld (k_ret),hl
        jp k_sys_exit
        ENDIF
k_sys_badid:  ld a,ERR_BADID
        jr k_sys_fail
k_sys_badst:  ld a,ERR_BADST
        jr k_sys_fail
k_sys_badname:
        ld a,ERR_BADNAME
        jr k_sys_fail
k_sys_nodrive:                       ; 31HU: missing/invalid d: prefix
        ld a,ERR_NODRIVE
        jr k_sys_fail

; k_drvsel (31HU): A = drive 0/1 -> k_sdcs := $FE-A ($FE = card 0,
; $FD = card 1).  Every keyword/probe card select goes through here so
; the CS-value mapping lives in one place.
k_drvsel:
        ld b,a
        ld a,$FE
        sub b
        ld (k_sdcs),a
        ret

; ---- visible-task switch core (§9.2, minus DMA: LDIR copies) -------------

; TASK_KILL (fn 4, USR 1284, 2026-11-17) -- parameter: id at $5B00
; (caller's slot 2, §12).  Kills task x: its six private pages are
; returned to the pool (R51) and its whole 48-byte TCB is wiped, so no
; page/flag/SP residue survives into the slot's next birth (the
; allocator's TCB cross-check would block every still-claimed page
; otherwise).  READY, PAUSED and BLOCKED targets may all be killed
; (spec §6.1), and the target's pending bit is cleared in every IPC
; channel mask so blocked publishers can complete.  Killing the
; VISIBLE task is allowed: the screen is handed to the CALLER first
; (k_do_switch), then the teardown runs; after the return the caller
; is the new visible task.  Refused (ERR_BADST) when the target does
; not exist, is the CALLER itself (the syscall return would land in
; pages that are being freed right now), or is the LAST schedulable
; task (at least one READY task must always remain).
; Returns BC = the killed task id on success; $FF00|code + A/carry = error.
k_sys_taskctl:
        ; 31KA roadmap 4d: the TASK_C keyword's kernel router. taskc_stub
        ; staged the target id at PB_TARGET and the state at PB_TCTL;
        ; route 1/2/3 into the existing USR-contract routines (each reads
        ; PB_TARGET itself, so the semantics -- the screen-owner handoff
        ; on kill, the pause-refusals, the resume state gates -- are the
        ; proven USR 1284/1304/1314 behaviour unchanged). 31KB: state 4
        ; (show screen) routes into k_sys_switch (the proven USR 1274
        ; contract: READY targets only, no-op when already visible) --
        ; this frees FORMAT from the planned 4e TASK_S keyword. Any other
        ; state fails BADST like a pause of a dead task: silent carry +
        ; $FF00|3, code sticky in k_lasterr (INFO x=7).
        ld a,(PB_TCTL)
        cp 1
        jp z,k_sys_kill
        cp 2
        jp z,k_sys_pause
        cp 3
        jp z,k_sys_resume
        cp 4
        jp z,k_sys_switch
        jp k_sys_badst

k_sys_kill:
        IFDEF NMT_TRACE
        ld a,ERR_NOSYS                ; removed in the TRACE variant
        jp k_sys_fail
        ELSE
        ld a,($5B00)
        cp 16
        jr nc,k_sys_badid
        ld c,a
        ld a,(k_cur)
        cp c
        jr z,k_sys_badst             ; self-kill would free the live frame
        ld a,(k_visible)
        cp c
        jr nz,.stchk
        ; the target owns the screen (page 10): hand the screen to
        ; the CALLER first.  k_do_switch parks the dying task's live
        ; plate into its own PRIVATE pages (freed together with the
        ; task below) and installs the caller's plate as page 10
        ; content; the bidirectional slot-2 fixup makes the caller
        ; the new visible task before this syscall returns.
        ld a,(k_cur)
        push bc
        call k_do_switch             ; clobbers AF/BC/DE/HL/IY (all saved)
        pop bc
.stchk:
        ld a,c
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        ld (k_swid),a               ; stash target state (k_swid free here)
        cp STATE_READY
        jr z,.live
        cp STATE_PAUSED
        jr z,.live
        cp STATE_BLOCKED
        jr z,.live
        jr k_sys_badst              ; no such live task
.live:  ; safeguard (2026-11-18): killing must leave >= 1 READY task.
        ; Only a READY target reduces the READY count, so only then can
        ; the count hit 1 (a self-paused caller's TCB is PAUSED; without
        ; this check it could kill the last READY task and k_pick's
        ; fallback would resume the just-wiped TCB).
        ld a,(k_swid)
        cp STATE_READY
        jr nz,.nocnt
        push bc
        call k_cnt_ready            ; A = READY count
        cp 1
        pop bc
        jr z,k_sys_badst            ; last schedulable task: refuse
.nocnt: call k_reap
        jp k_sys_exit
        ENDIF

; k_reap: C = the task to destroy. The shared tail of the kill syscall
; and the 31FK resume guard: STATE_FREE (out of the scheduler), the
; target's pending IPC bits cleared in all 16 channel masks, its six
; pages returned to the pool, the TCB wiped. Clobbers AF/BC/DE/HL.
; k_ret/k_err get the killed id / no-error so the syscall exit
; contract holds (the tick-side caller simply ignores them).
k_reap: ld a,c
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        xor a
        ld (hl),a                    ; out of the scheduler (STATE_FREE)
        ; IPC cleanup (proposal §4.4): clear the target's pending bit in
        ; all 16 channel masks so blocked publishers can complete
        ; (31KM 4l: the masks are WORDS -- the bit lives at byte
        ; ipc_mask[2*ch + (id >= 8)], so the walk strides two bytes)
        ld a,c
        and 7
        ld e,a
        inc e
        ld a,1
.kmsh:  dec e
        jr z,.kmshd
        add a,a
        jr .kmsh
.kmshd: cpl
        ld d,a                      ; D = ~(bit within the byte)
        ld e,0                      ; E = channel index
        ; 2026-11-18 FIX (kill hang): the old body did "ld de,ipc_mask"
        ; inside the loop, clobbering BOTH the counter E and the mask D --
        ; E took the low byte of the ipc_mask address, cp 16 never matched
        ; and the loop spun forever with DI, scribbling kernel data
        ; (hardware symptom: killing a task hangs the machine).  Index via
        ; A so D/E survive.
.kmcl:  ld hl,ipc_mask
        ld a,e
        add a,a                     ; A = 2*E (word stride, 31KM 4l)
        add a,l
        ld l,a                      ; HL = ipc_mask + 2*E
        jr nc,.kmc1
        inc h
.kmc1:  ld a,c                      ; killed id
        cp 8
        jr c,.kmc2
        inc hl                      ; hi byte for ids 8-15
.kmc2:  ld a,(hl)
        and d
        ld (hl),a
        inc e
        ld a,e
        cp 16
        jr nz,.kmcl
        ld a,c
        call k_tcbhl
        ld de,TCB_PAGES
        add hl,de                    ; HL = the six page fields
        ld b,6
.kpg:   push bc
        push hl
        ld a,(hl)
        call k_free_page
        pop hl
        pop bc
        inc hl
        djnz .kpg
        ld a,c
        call k_tcbhl
        ld b,TCB_SIZE
        xor a
.kz:    ld (hl),a                    ; wipe: pages, priv, SP/PC, flags
        inc hl
        djnz .kz
        ld h,0
        ld l,c
        ld (k_ret),hl                ; BC = the killed task id
        xor a
        ld (k_err),a
        ret

; TASK_INFO (fn 5, USR 1294, 2026-11-18) -- parameter: selector at $5B00
; (caller's slot 2, §12).  Combines the former who-am-i / who-owns-the-
; screen queries with the task-list masks:
;   x=1  BC = the CALLING task's id (k_cur)          -- "who am I"
;   x=2  BC = the screen-owning task's id (k_visible) -- "who has it"
;   x=3  BC = 16-bit mask of EXISTING tasks (state != FREE)
;   x=4  BC = 16-bit mask of RUNNING tasks (state READY = exists and
;        not paused; the visible task is always READY, pause refuses it)
;   x=5  BC = 16-bit mask of PAUSED tasks (state PAUSED)
;   x=6  BC = 16-bit mask of BLOCKED tasks (state BLOCKED, IPC wait)
;   x=7  BC = last syscall error code (k_lasterr, 0 = none since boot) --
;        the keyword layer (LOAD/SAVE) discards BC, so this is how a
;        failed LOAD "f" is diagnosed from BASIC
;   x=8  BC = SD/FAT status: $80 | (FAT32 ? 2 : 0) | (SDHC ? 1 : 0),
;        valid after the first CAT/LOAD (0 = SD not initialised yet)
;   x=9..16 RETIRED (31HQ): the hunt-era witnesses (fxel/faddr/ffar/
;        tstate/tpc/tipc/tplate/dump) are gone; x>=9 (except 20..24) ->
;        ERR_BADID ($FF02).  Their page-16 bytes are the module stack
;        headroom (SP=$3FF0 during page-17 runs).
;   x=24 the load-stage witness (31HQ): BC = $FF00|k_ldstage -- the
;        check the LAST k_load_engine run died at (15 = success), so
;        POKE 23296,24: PRINT USR 1294 right after a failed LOAD names
;        it; the probe also sets k_lasterr := stage
;   x=17/x=18 RETIRED (31GY, guard-cleanup step 5): the 31DV inject
;        counters are gone; x>=17 -> ERR_BADID ($FF02)
;   x=20 select SD card: POKE 23297,n (0 = built-in, 1 = second card);
;        returns the previously selected card number
;   masks: bit n = task n, so BASIC tests with e.g. IF m AND 4 ...
;   x=0 or x>31, or any other selector -> ERR_BADID ($FF02)
; 31DG: the hunt probe set is retired with the closure of the BIGFIL
; child-death and drive-1 chapters (31DF/CELLSO 291744): x=9..17 (the
; .fattab cell table), x=18 (trusted sector read), x=19 (the octal
; protocol analyzer + its k_dbg_* painters), x=21..26/28/30 (the load
; witnesses, scanner, EOC decider) and x=31 (the bank view) are gone;
; the k_sdr1/k_sdstat driver stores went with them.  The witnesses live
; on in the fixture TAPs (SDTEST/SDG2/CELLSO) and in the manual's
; history section; MTTEST's selector use (1-8, 20, badid paths) is
; unchanged.  x=8 and x=20 stay: MTTEST's CAT test reads x=8 and x=20
; is the only drive-1 selector.
; Removed in the TRACE build: the interactive USR-1294 probe web is
; replaced by the one-command k_trace diagnostic (every value printed).
        IFNDEF NMT_TRACE
k_sys_info:
        ld a,($5B00)
        cp 32                       ; 31CB: x=31 bank view added
        jr c,.rngok
        jp k_sys_badid
.rngok: or a
        jr nz,.selok
        jp k_sys_badid
.selok: cp 1
        jp z,.whoami
        cp 2
        jp z,.whovis
        cp 7
        jp z,.lasterr
        cp 8
        jp z,.sdstat
        cp 20
        jp z,.sdcard
        cp 21
        jp z,.sdwtest               ; 31HA: SD write self-test (page 17)
        cp 22
        jp z,.sdwtest2              ; 31HC: FAT create/delete cycle (page 17)
        cp 23
        jp z,.sdwtest3              ; 31HI: TAP build/read-back/erase cycle
        cp 24
        jp z,.ldstage               ; 31HQ: the load-stage witness
        cp 17
        jp z,.tcbchk                ; 31IA: TCB checksum probe
        cp 18
        jp z,.tcbpg                 ; 31IA: TCB page-fields probe
        cp 9
        jp nc,k_sys_badid           ; 31HQ: the hunt-era witnesses x=9..16
                                    ; (fxel/faddr/ffar/tstate/tpc/tipc/
                                    ; tplate/dump) are retired -- their
                                    ; page-16 bytes are the module stack
                                    ; headroom (SP=$3FF0 during page-17
                                    ; runs; 31HP's .TAP default had left
                                    ; two bytes: the first nested module
                                    ; call would smash kernel code).
                                    ; x=3..6 still falls through to the
                                    ; mask walk below
        ; x = 3/4/5/6: walk the 16 TCBs, build the mask in (k_ret)
        ld c,a                  ; C = selector
        xor a
        ld (k_ret),a
        ld (k_ret+1),a
        ld b,0                  ; B = task id
.mloop: ld a,b
        call k_tcbhl            ; HL = TCB[b] (clobbers AF/DE/HL)
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        ld (k_tmp),a            ; stash the state (k_tmp is free here)
        ld a,c
        cp 3
        jr nz,.n3
        ld a,(k_tmp)
        or a                    ; FREE?
        jr z,.next
        jr .set
.n3:    cp 4
        jr nz,.n4
        ld a,(k_tmp)
        cp STATE_READY
        jr nz,.next
        jr .set
.n4:    ld a,(k_tmp)            ; x=5
        cp STATE_PAUSED
        jr nz,.n5
        jr .set
.n5:    ld a,(k_tmp)            ; x=6: blocked (IPC wait)
        cp STATE_BLOCKED
        jr nz,.next
.set:   push bc                 ; set bit B in the 16-bit (k_ret) mask
        ld a,b
        ld hl,k_ret
        cp 8
        jr c,.setlo
        inc hl                  ; ids 8-15 live in the high byte
        sub 8
.setlo: or a
        ld b,1
        jr z,.or
.bs:    sla b                   ; (Z80 has no add b,b: ADD targets A only --
        dec a                   ; the 2026-11-18 bug assembled as add a,b
        jr nz,.bs               ; and every live task set bit 0)
.or:    ld a,b
        or (hl)
        ld (hl),a
        pop bc
.next:  inc b
        ld a,b
        cp 16
        jr nz,.mloop
        ld hl,(k_ret)
        jp k_modrun.done
.whoami: ld a,(k_cur)
        jr .retid
.whovis: ld a,(k_visible)
.retid: ld h,0
        ld l,a
        ld (k_ret),hl
        jp k_modrun.done
; 31IA: the keeper-TCB corruption hunt (the button-switch crashes).
; x=17: POKE 23297,id -> BC = XOR of TCB[id]'s 48 bytes (a change
; detector: record it right after the task's birth, re-check after
; each suite phase -- the moment it changes names the corrupting
; test line).  x=18: POKE 23297,id -> BC = (PRIVPG << 8) | PAGES[0]:
; the two page fields k_do_switch trusts -- a corrupt PRIVPG puts a
; FOREIGN page into the display (the 071915 screenshot pattern), a
; corrupt PAGES[0] remaps the task's own slot 2 into the weeds.  id
; 0-15, else $FF02.  Runs in the caller's context, pure TCB reads.
.tcbchk: ld a,($5B01)
        cp 16
        jp nc,k_sys_badid
        call k_tcbhl
        ld b,TCB_SIZE
        xor a
.tcx:   xor (hl)
        inc hl
        djnz .tcx
        jr .ret8
.tcbpg: ld a,($5B01)
        cp 16
        jp nc,k_sys_badid
        call k_tcbhl
        ld de,TCB_PRIVPG
        add hl,de                   ; HL = &PRIVPG -- read it FIRST: the
        ld b,(hl)                   ; 31IA bug did ld l,a (PAGES[0]) before
        ld de,TCB_PAGES-TCB_PRIVPG  ; this pointer work, clobbering HL's low
        add hl,de                   ; byte: the "PRIVPG" half of every
        ld a,(hl)                   ; reading came from a garbage address
        ld l,a                      ; ($3100+PAGES[0]+8 etc) and the whole
        ld h,b                      ; H column of the P1-P9 data was void.
        ld (k_ret),hl
        jp k_modrun.done            ; 29 bytes: size-pinned, KTCB stays $31E2
.lasterr: ld a,(k_lasterr)
.ret8:   ld l,a                     ; shared byte-result tail (31CB x=31)
        ld h,0
        ld (k_ret),hl
        jp k_modrun.done
.sdstat: ld a,(k_sdhc)
        or $80
        ld l,a
        ld a,(k_fattype)
        cp 32
        jr nz,.s16
        set 1,l
.s16:   ld h,0
        ld (k_ret),hl
        jp k_modrun.done
.sdcard: ; x=20: card number in $5B01 (0/1); returns the previous card
        ld a,($5B01)
        cp 2
        jp nc,k_sys_badid
        ld b,a
        ld a,(k_sdcs)               ; old CS
        or a
        jr nz,.hcs
        ld a,$FE                    ; not defaulted yet: card 0
.hcs:   push af
        ld a,$FE
        sub b                      ; new CS: $FE - card
        ld (k_sdcs),a
        xor a                      ; F4 (review-drive1-sd.md): the mode
        ld (k_sdhc),a              ; cell is stale until the next sd_init
        ld (k_fattype),a           ; re-derives it, so x=8 reports the NEW
                                    ; card, not the previous one.  31HM:
                                    ; k_fattype is stale the same way --
                                    ; the OLD card's FAT type survived the
                                    ; select, so x=8's bit 1 (FAT32) lied
                                    ; about which card was current until
                                    ; the next fat_init re-derived it
        pop af
        ld b,a
        ld a,$FE
        sub b                      ; A = previous card number
        ld l,a
        ld h,0
        ld (k_ret),hl
        jp k_modrun.done
.sdwtest:                        ; x=21: the SD write self-test entry
        ld a,$FD                  ; 31HU: the probes carry their own card
        ld (k_sdcs),a             ; select (card 1) -- k_modrun no longer
        ld hl,swt_main            ; forces it
        jr .sdmod
.sdwtest2:                       ; x=22: the FAT create/delete cycle
        ld a,$FD
        ld (k_sdcs),a
        ld hl,swt2_main
        jr .sdmod
.sdwtest3:                       ; x=23: the TAP build cycle (phase 4)
        ld a,($5B01)             ; 31HJ: the crash-bisect cutoff -- POKE
        ld (k_swtcut),a          ; 23297,K makes the probe run phases
        ld a,($5B33)             ; 31IQ: mode 2 only when the cell is
        cp 1                     ; EXACTLY 1 -- a space ($20) or any
        jr nz,.sdw3b             ; other residue (CAT listing buffer
        ld a,(PB_START)          ; starts at $5B00 and scribbles it)
        ld l,a                   ; falls through to mode 0. The 31IP
        ld a,(PB_START+1)        ; run proved the residue: b33=32 took
        ld h,a                   ; the mode-2 path on every suite run
        ld (k_ldstart),hl        ; since 31IE.
        ld a,(PB_LEN)
        ld l,a
        ld a,(PB_LEN+1)
        ld h,a
        ld (k_ldlen),hl          ; save cells: POKE 23298/23299 (start
        ld a,1                   ; lo/hi), 23300/23301 (len lo/hi).
        ld (k_ldtype),a          ; k_swtmode=2 keeps EVERY probe phase
        ld a,2                   ; (read-back, erase, net-zero), so the
        ld (k_swtmode),a         ; cutoff bisects a hang. 31IQ: NO name
        jr .sdw3c                ; copy here -- slot 7 does not map
.sdw3b: xor a                    ; page 17 yet at entry time; the
        ld (k_swtmode),a         ; module's own phase-2 copy (correct
        xor a                    ; source) now runs for modes 0 AND 2
        ld (k_ldtype),a          ; (only mode 1, a real SAVE, keeps
.sdw3c: ld a,$FD                  ; k_name that k_sys_save set).
        ld (k_sdcs),a             ; k_modrun force had it
        ld hl,swt3_main          ; 1..K-1 then pass cleanly; 255 = all
        jr .sdmod
.ldstage:                        ; x=24: the load-stage witness (31HQ)
        ld a,$FD                  ; 31HU: card 1
        ld (k_sdcs),a
        ld hl,swt4_main          ; A = k_ldstage travels the module
        jr .sdmod                ; .wtfail path: BC = $FF00|stage
.sdmod:
k_modrun:                        ; 31HL: k_sys_save enters here too
        ld (k_swtfn),hl         ; the shared page-17 module dispatch
        ; The page-17 module runs with slot 7 remapped to page 17, so
        ; the caller's stack -- whose SP lives in its own slot-7 page
        ; -- is NOT usable: SP switches to the kernel-page gap ($3FF0)
        ; for the duration (the kernel page is always mapped at slot 1
        ; during a syscall; DI is already set by the dispatcher, so no
        ; tick can preempt the remap).  31HU: the drive selector is no
        ; longer forced -- the CALLER selects the card in k_sdcs
        ; (k_sys_save/k_sys_erase from the name's d: prefix, the x=
        ; 21/22/23/24 probes card 1) and k_modrun only saves/restores
        ; it across the module run.
        ; 31HB FIX: the module verdict is branched on IMMEDIATELY --
        ; the 31HA cut pushed AF on the kernel stack and popped it
        ; AFTER the SP restore, i.e. off the caller's stack, eating
        ; one word of the dispatcher's register frame: the syscall
        ; exit then restored every register one word off and derailed
        ; the caller (the 061814 freeze + reset to the boot menu).
        ld (k_swtsp),sp
        ld sp,$3FF0
        ld a,(k_sdcs)              ; 31HU: the caller's select travels in,
        ld (k_swtcs),a             ; saved and restored by .wtrest after
        nextreg $57,17              ; slot 7 := page 17 (the module)
        IFDEF NMT_LOADPROBE          ; 31JT probe: cyan = the module is
        ld a,5                       ; mapped, swt_disp (the engine call
        out ($FE),a                  ; itself) is next
        ENDIF
        call swt_disp
        IFDEF NMT_LOADPROBE          ; 31JU probe V2: green = the module
        push af                      ; RETURNED (AF parked: the verdict
        ld a,4                       ; half must ride .wtfail's push);
        out ($FE),a                  ; standing green = post-module hang
        pop af
        ENDIF
        jr c,.wtfail               ; branch while still on the kernel stack
        call .wtrest               ; slot 7 + selector back (SP untouched)
        ld sp,(k_swtsp)
        jp k_modrun.done            ; 31HW: k_ret is the module entry's
                                    ; business (the mains zero it at their
                                    ; pass tails; swt6/swt8 set it)
.wtfail: push af                    ; 31HD: the module's A is the failure
        call .wtrest               ; code ($05 x=21 / $10+phase x=22);
        pop af                     ; push+pop both land on the kernel
        ld sp,(k_swtsp)            ; stack while SP=$3FF0 and the pop is
        jp k_sys_fail               ; strictly BEFORE the SP restore (31HB)
.wtrest: ld a,(k_cur)              ; slot 7 := back to the caller's page 7
        call k_tcbhl               ; HL = TCB[k_cur] (A/DE/HL die here)
        ld de,TCB_PAGES+5
        add hl,de
        ld a,(hl)
        nextreg $57,a
        ld a,(k_swtcs)
        ld (k_sdcs),a
        ret
.done:  xor a
        ld (k_err),a
        jp k_sys_exit

        ENDIF                       ; (k_sys_info TRACE strip)

; TASK_PAUSE (fn 7, USR 1304, 2026-11-18) -- parameter: id at $5B00
; (caller's slot 2, §12).  Sets the target's TCB state to PAUSED:
; k_pick only ever schedules STATE_READY, so a paused task consumes no
; slices and its FRAMES stops advancing (R10/R61).  Pausing the task
; that OWNS THE SCREEN is refused with ERR_BADST -- that could lock
; the user out of the machine (the visible task must always stay
; schedulable).  Nonexistent or already-paused targets are ERR_BADST;
; id > 15 is ERR_BADID.  Returns BC = the paused task id.
k_sys_pause:
        IFDEF NMT_TRACE
        ld a,ERR_NOSYS                ; removed in the TRACE variant
        jp k_sys_fail
        ELSE
        ld a,($5B00)
        cp 16
        jr c,.rngok
        jp k_sys_badid
.rngok: ld c,a
        ld a,(k_visible)
        cp c
        jr nz,.notvis
        jp k_sys_badst               ; never pause the screen owner
.notvis:
        ld a,c
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_READY
        jr z,.live
        jp k_sys_badst               ; not live, or already paused
.live:  ld a,STATE_PAUSED
        ld (hl),a
        ld h,0
        ld l,c
        ld (k_ret),hl                ; BC = the paused task id
        xor a
        ld (k_err),a
        jp k_sys_exit
        ENDIF

; TASK_RESUME (fn 8, USR 1314, 2026-11-18) -- parameter: id at $5B00.
; PAUSED -> READY; anything else is ERR_BADST.  Returns BC = the id.
k_sys_resume:
        IFDEF NMT_TRACE
        ld a,ERR_NOSYS                ; removed in the TRACE variant
        jp k_sys_fail
        ELSE
        ld a,($5B00)
        cp 16
        jr c,.rngok
        jp k_sys_badid
.rngok: ld c,a
        ld a,c
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_PAUSED
        jr z,.waspaused
        jp k_sys_badst               ; not paused
.waspaused:
        ld a,STATE_READY
        ld (hl),a
        ld h,0
        ld l,c
        ld (k_ret),hl                ; BC = the resumed task id
        xor a
        ld (k_err),a
        jp k_sys_exit
        ENDIF

; ---------------- IPC engine (proposal-task-ipc.md §4, 2026-11-18) --------
; Kernel-only 48-byte mailbox: ipc_data[16] + ipc_mask[16 words].  Any
; task may use any channel; mask bit n addresses task n (0-15, 31KM 4l:
; bit n of the lo byte = task n of 0-7, bit n of the hi byte = task
; n+8).  mask = PENDING readers (bit set = still must read).  Publish
; blocks until the mask word == 0; read blocks until own bit set.
; The IPC engine (and publish/read) is removed in TRACE builds; k_ipc_wake
; is stubbed because k_tick calls it.

        IFDEF NMT_TRACE
k_ipc_wake:                          ; TRACE: no IPC, nothing to wake
        ret
        ELSE

; k_cnt_ready: A = number of READY TCBs (clobbers A,BC,DE,HL)
; 31KN FIX: the counter was E, but the loop body's `ld de,TCB_STATE`
; reloads E with $16 EVERY iteration (and k_tcbhl's `ld de,KTCB`
; clobbers it between them) -- the routine returned $16 (22) instead
; of the count, so EVERY "would leave zero READY tasks" guard built on
; it (k_sys_read, k_sys_publish, k_sys_kill's last-READY check) read
; 22 >= 2 and never refused.  The single-task RECV that parked on
; this broken guard was the 31KN livelock: the park handover
; (k_block_go -> k_tick -> k_pick) fell through k_pick's stay-on-cur
; fallback and resumed the just-parked task at its STACK-BC landing
; word with the parked frame's own BC (= the channel number) -- RECV
; "returned" 1 every round, the program spun at full speed through
; the kernel tick while its TCB said BLOCKED, and a BREAK on that
; zombie (state BLOCKED, running anyway) survived only until another
; task was born: k_pick then had a READY task to run, the fallback
; never fired again, and the zombie was never resumed -- pmark's
; "task 0 freezes after PRINT TASK_N".  C as the counter: C survives
; both the `ld de` reload and k_tcbhl, and no caller holds C across
; the call (k_sys_kill pushes BC; the read/publish guards reload
; everything they need after it).
k_cnt_ready:
        ld c,0
        ld b,0
.cr:    ld a,b
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_READY
        jr nz,.crn
        inc c
.crn:   inc b
        ld a,b
        cp 16
        jr nz,.cr
        ld a,c
        ret

; k_cnt_run: A = number of tasks that can run WITHOUT any external
; event: READY tasks plus BLOCKED tasks whose wake condition is
; already satisfied (a publish waiter whose channel word is clear, a
; read waiter whose own bit is set -- k_ipc_wake wakes exactly those
; at the next tick).  The 31KN park guards must use THIS count, not
; k_cnt_ready: a healthy IPC park routinely leaves the caller the
; only READY task because the tasks it cooperates with are BLOCKED
; but wakeable (the mc-demo broadcast: the sim parks on SEND 1 while
; NAV+NUM sit on the channel it just posted to; MCMAIN parks on
; RECV 0 while the sim is a publish waiter whose word just cleared).
; Refusing those parks starves every broadcast: the SEND returns
; 65283, the data is lost, the audience never wakes.  k_cnt_ready
; (pure READY count) stays for k_sys_kill's last-READY check.
; Clobbers A,BC,DE,HL (C is the counter, 31KN heritage: C survives
; k_tcbhl and the ld de reloads).
k_cnt_run:
        ld c,0
        ld b,0
.crl:   ld a,b
        call k_tcbhl
        ld (k_tmp),hl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_READY
        jr z,.crw
        cp STATE_BLOCKED
        jr nz,.crn2              ; PAUSED/FREE: cannot run
        ; BLOCKED: wake condition already met?  (the kind cell is read
        ; FIRST -- `ld de,TCB_IPCK` destroys E, so a channel stashed in
        ; E before it dies: 31KO, the first PCOUNT run.  Each branch
        ; re-fetches its own channel after the de-loading is done.)
        ld hl,(k_tmp)
        ld de,TCB_IPCK
        add hl,de
        ld a,(hl)
        cp 1
        jr z,.crp                ; publish waiter
        cp 2
        jr nz,.crn2              ; stale kind cell: not wakeable
        ; read waiter: E = channel, own bit set in the word?
        ld hl,(k_tmp)
        ld de,TCB_IPCC
        add hl,de
        ld e,(hl)
        ld a,e
        add a,a                  ; A = 2*ch (word stride, 31KM 4l)
        ld hl,ipc_mask
        add a,l
        ld l,a
        jr nc,.crr0
        inc h
.crr0:  ld a,b
        cp 8
        jr c,.crr1
        inc hl                   ; ids 8-15 live in the hi byte
.crr1:  ld a,b
        and 7
        ld d,a
        inc d
        ld a,1
.crrs:  dec d
        jr z,.crrd
        add a,a
        jr .crrs
.crrd:  and (hl)
        jr nz,.crw              ; own bit set: wakeable
        jr .crn2
.crp:   ; publish waiter: E = channel, channel word == 0?
        ld hl,(k_tmp)
        ld de,TCB_IPCC
        add hl,de
        ld e,(hl)
        ld a,e
        add a,a
        ld hl,ipc_mask
        add a,l
        ld l,a
        jr nc,.crp0
        inc h
.crp0:  ld a,(hl)
        inc hl
        or (hl)
        jr z,.crw               ; word clear: wakeable
        jr .crn2
.crw:   inc c
.crn2:  inc b
        ld a,b
        cp 16
        jr nz,.crl
        ld a,c
        ret

; k_pub_aud: A = 1 if any task in the SEND mask (ipc_w+2/+3) is a
; BLOCKED read waiter on the channel being published to (ipc_w).
; 31KN: such a task is woken BY the very post below -- k_ipc_wake
; sees its newly-set bit at the next tick -- so its presence alone
; keeps the machine alive and the publish park is safe even when the
; caller is the only READY task and nobody else is wakeable yet.
; Clobbers A,BC,DE,HL.
k_pub_aud:
        ld c,0                   ; C = task id under test
.palp:  ld a,c
        and 7
        ld e,a
        inc e
        ld a,1
.palsh: dec e
        jr z,.palshd
        add a,a
        jr .palsh
.palshd: ld e,a                 ; E = bit within the byte
        ld a,c
        cp 8
        ld a,(ipc_w+2)           ; mask lo
        jr c,.pallo
        ld a,(ipc_w+3)           ; mask hi
.pallo: and e
        jr z,.paln               ; not in the mask: next id
        push bc
        push de
        ld a,c
        call k_tcbhl
        ld (k_tmp),hl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_BLOCKED
        jr nz,.palx
        ld hl,(k_tmp)
        ld de,TCB_IPCC
        add hl,de
        ld a,(ipc_w)
        cp (hl)
        jr nz,.palx              ; parked on another channel
        ld hl,(k_tmp)
        ld de,TCB_IPCK
        add hl,de
        ld a,(hl)
        cp 2
        jr nz,.palx              ; not a read waiter
        pop de
        pop bc
        ld a,1
        ret                      ; audience found: the post feeds it
.palx:  pop de
        pop bc
.paln:  inc c
        ld a,c
        cp 16
        jr nz,.palp
        xor a
        ret

; k_ipc_wake: called from k_tick before k_pick.  Walks the 16 TCBs; a
; BLOCKED task whose condition is met becomes READY and its result is
; injected into the saved frame (BC at SP+18, AF at SP+20) through the
; task's own slot-7 page mapped into the scratch window.  Never uses
; k_ret: the woken task is not running, and another task's syscall could
; clobber k_ret first.  Clobbers AF/BC/DE/HL; slot 5 is remapped here but
; k_tick re-maps all slots 2-7 for the incoming task right after.
k_ipc_wake:
        ld b,0                      ; B = task id
.iwlp:  ld a,b
        call k_tcbhl
        ld (k_tmp),hl               ; TCB base
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        cp STATE_BLOCKED
        jr z,.iwb
        jp .iwn
.iwb:
        ld hl,(k_tmp)
        ld de,TCB_IPCC
        add hl,de
        ld a,(hl)
        ld (ipc_w),a                ; channel
        ld hl,(k_tmp)
        ld de,TCB_IPCK
        add hl,de
        ld a,(hl)
        ld (ipc_w+1),a              ; kind (1=publish, 2=read)
        ld a,(ipc_w+1)
        cp 1
        jr nz,.iwrd
        ; publish waiter: wake when the mask WORD == 0; result = channel
        ld a,(ipc_w)
        add a,a                     ; A = 2*ch (word stride, 31KM 4l)
        ld hl,ipc_mask
        add a,l
        ld l,a
        jr nc,.iwp0
        inc h
.iwp0:  ld a,(hl)
        inc hl
        or (hl)                     ; mask lo | mask hi
        jp nz,.iwn
        ld a,(ipc_w)
        ld (ipc_w+4),a
        jr .iwgo
.iwrd:  ; read waiter: wake when own bit (1 << id) is set in the word
        ld a,b
        and 7
        ld c,a
        inc c
        ld a,1
.iwsh:  dec c
        jr z,.iwshd
        add a,a
        jr .iwsh
.iwshd: ld c,a                      ; C = my bit within the byte (C is
                                    ; only used before the "ld de,ipc_data"
                                    ; below -- 31KM 4l retired the old "C
                                    ; survives ld de,ipc_* / D=$3A" dance:
                                    ; the mask byte is addressed via HL)
        ld a,(ipc_w)
        add a,a                     ; A = 2*ch
        ld hl,ipc_mask
        add a,l
        ld l,a
        jr nc,.iwr0
        inc h
.iwr0:  ld a,b                      ; ids 8-15 live in the hi byte
        cp 8
        jr c,.iwr1
        inc hl
.iwr1:  ld a,(hl)
        and c
        jp z,.iwn                   ; own bit not set: keep walking
        ; clear my bit in the mask byte (the 2026-11-18 deadlocked-
        ; publisher lesson stays: the clear must hit the canonical copy)
        ld a,(hl)
        ld e,a
        ld a,c
        cpl
        and e
        ld (hl),a                   ; mask byte &= ~mybit
        ; result = data
        ld a,(ipc_w)
        ld l,a
        ld h,0
        ld de,ipc_data
        add hl,de
        ld a,(hl)
        ld (ipc_w+4),a              ; result = data
.iwgo:  ; inject result (ipc_w+4) into the saved frame, set READY
        ld a,b
        call k_tcbhl
        ld de,TCB_PAGES+5           ; slot-7 page
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50, a
        ld hl,(k_tmp)
        ld de,TCB_SP
        add hl,de
        ld a,(hl)
        inc hl
        ld h,(hl)
        ld l,a                      ; HL = saved SP
        ; 31GU: the 31EK stale-SP floor + its $08B2 refusal counter
        ; REMOVED (guard-cleanup step 1 of 6; the phantom is dead and
        ; every healthy park sample read $2D2B in 042036, so the park
        ; band is trusted again). The wake inject now relies only on
        ; the 31DJ frame-word check (that goes at step 2).
.iwbOK: ld de,18                    ; -> saved BC word
        add hl,de                   ; -> saved BC word
        ld de,SCRATCH_ADR-$E000
        add hl,de                   ; view address in the scratch window
        ; 31GV: the 31DJ frame-word re-check (the $2B/$2D words at
        ; SP+22) REMOVED (guard-cleanup step 2 of 6), together with
        ; the .iwbad refusal block and its $08B2 counter -- the wake
        ; inject is now fully unguarded; HL carries the quad target.
        ; 31FJ: the 31EI inject-witness writes are RETIRED -- k_iw is
        ; now the FIRST-WILD-LANDING latch (see the tick witness); the
        ; quad injection itself is unchanged, HL carries the target.
        ld a,(ipc_w+4)
        ld (hl),a                   ; C = result
        inc hl
        xor a
        ld (hl),a                   ; B = 0
        inc hl
        ld (hl),a                   ; A = 0
        inc hl
        ld (hl),a                   ; F = 0 (carry clear = success)
        ld hl,(k_tmp)
        ld de,TCB_STATE
        add hl,de
        ld (hl),STATE_READY
        ; 31GY: the 31DS per-task/global inject counters removed
        ; (guard-cleanup step 5 of 6)
        jr .iwn                     ; healthy wake done: keep walking
.iwn:   inc b
        ld a,b
        cp 16
        jr z,.iwd
        jp .iwlp
.iwd:   ret

; k_chk_half: RETIRED (31KM roadmap 4l) -- the mask words address tasks
; 0-15 directly, so any task may use any channel.  The remaining guards
; in publish/read: channel < 16, self-bit not in the caller's own mask,
; every masked target exists, the channel must be free.

; k_sys_publish (fn 9, USR 1324): $5B00=c, $5B01=d, $5B02/$5B03=m (16-bit
; LE: lo = tasks 0-7, hi = tasks 8-15 -- 31KM 4l) -- copied to kernel RAM
; immediately (the caller's plate may be parked after a block).
k_sys_publish:
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: YELLOW = fn 9
        push af                     ; entered (kernel side of SEND)
        ld a,6
        out ($FE),a
        pop af
        ENDIF
        ld a,($5B00)
        cp 16
        jr c,.pr1
        jp k_sys_badid
.pr1:   ld (ipc_w),a                ; channel
        ld a,($5B01)
        ld (ipc_w+1),a              ; data
        ld a,($5B02)
        ld (ipc_w+2),a              ; mask lo
        ld a,(PB_IPCH)
        ld (ipc_w+3),a              ; mask hi
        xor a                       ; 31KM 4l hardening: clear the hi cell
        ld (PB_IPCH),a              ; so a stale PB_START hi can never leak
                                    ; into the next old-style USR publish
        ; caller must not be inside its own mask (self-deadlock); 31KM 4l:
        ; the bit lives in the lo byte (ids 0-7) or hi byte (ids 8-15)
        ld a,(k_cur)
        and 7
        ld c,a
        inc c
        ld a,1
.psh:   dec c
        jr z,.pshd
        add a,a
        jr .psh
.pshd:  ld c,a                      ; C = caller's bit within the byte
        ld a,(k_cur)
        cp 8
        ld a,(ipc_w+2)              ; mask lo
        jr c,.pslo
        ld a,(ipc_w+3)              ; mask hi
.pslo:  and c
        jr z,.pnoself
        jp k_sys_badst
.pnoself:
        ; every masked target must exist (state != FREE): 16-bit walk
        ; (31KM 4l -- bits 0-7 of the lo byte = ids 0-7, bits 0-7 of the
        ; hi byte = ids 8-15)
        ld c,0                      ; C = task id under test
.ptlp:  ld a,c
        and 7
        ld e,a
        inc e
        ld a,1
.ptsh:  dec e
        jr z,.ptshd
        add a,a
        jr .ptsh
.ptshd: ld e,a                      ; E = bit within the byte
        ld a,c
        cp 8
        ld a,(ipc_w+2)              ; lo
        jr c,.ptlo
        ld a,(ipc_w+3)              ; hi
.ptlo:  and e
        jr z,.ptln                  ; bit clear: next id
        push bc
        push de
        ld a,c
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        pop de
        pop bc
        or a
        jr nz,.ptln             ; live
        jp k_sys_badst          ; nonexistent target
.ptln:  inc c
        ld a,c
        cp 16
        jr nz,.ptlp
        ; channel must be free (mask word == 0): no silent overwrite
        ld a,(ipc_w)
        add a,a                     ; A = 2*ch
        ld hl,ipc_mask
        add a,l
        ld l,a
        jr nc,.pfre0
        inc h
.pfre0: ld a,(hl)
        inc hl
        or (hl)
        jr nz,.pbusy
        ; blocking publish (mask != 0): park only if the machine stays
        ; alive.  31KN: a masked same-channel read waiter is woken BY
        ; this very post (k_ipc_wake, next tick) -- it is a lifeline
        ; even when the caller is the only READY task (the mc-demo
        ; broadcast: NAV+NUM parked on ch1, the sim alone READY).
        ; Otherwise refuse only if nothing else can run (READY now or
        ; wakeable at the next tick) -- that park would lock out.
        ld a,(ipc_w+2)
        ld e,a
        ld a,(ipc_w+3)
        or e
        jr z,.ppost             ; mask == 0: nothing to wait for
        call k_pub_aud
        or a
        jr nz,.ppost            ; the post itself wakes a reader
        call k_cnt_run
        cp 2
        jr c,.pbusy             ; nothing else can run: would lock out
        ; post data + mask into the canonical mailbox
.ppost: ld a,(ipc_w)
        ld l,a
        ld h,0
        ld de,ipc_data
        add hl,de
        ld a,(ipc_w+1)
        ld (hl),a
        ld a,(ipc_w)
        add a,a                     ; A = 2*ch
        ld hl,ipc_mask
        add a,l
        ld l,a
        jr nc,.ppst0
        inc h
.ppst0: ld a,(ipc_w+2)
        ld (hl),a                   ; mask lo
        inc hl
        ld a,(ipc_w+3)
        ld (hl),a                   ; mask hi
        ; mask == 0: return at once, BC = channel
        ld a,(ipc_w+2)
        ld e,a
        ld a,(ipc_w+3)
        or e
        jr z,.pret
        ; arm the block record and suspend: state BLOCKED, then push one
        ; AF(I) word so the frame is tick-shaped, then run the normal
        ; tick path (save SP, FRAMES, keyboard, pick, resume)
        ld a,(k_cur)
        call k_tcbhl
        ld (k_tmp),hl
        ld de,TCB_IPCC
        add hl,de
        ld a,(ipc_w)
        ld (hl),a
        ld hl,(k_tmp)
        ld de,TCB_IPCK
        add hl,de
        ld a,1                  ; publish waiter
        ld (hl),a
        ld hl,(k_tmp)
        ld de,TCB_STATE
        add hl,de
        ld (hl),STATE_BLOCKED
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: BLACK = the publish
        push af                     ; block ARMED (k_block_go next)
        xor a
        out ($FE),a
        pop af
        ENDIF
        jp k_block_go
.pbusy: jp k_sys_badst
.pret:  IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: BRIGHT MAGENTA = the
        push af                     ; mask-0 immediate return (BC=channel)
        ld a,11
        out ($FE),a
        pop af
        ENDIF
        ld a,(ipc_w)
        ld c,a
        ld b,0
        ld (k_ret),bc               ; BC = channel
        xor a
        ld (k_err),a
        jp k_sys_exit

; k_block_go: the common blocking tail for k_sys_publish/k_sys_read.
; 31GW: the 31EL phantom-park refusal REMOVED (guard-cleanup step 3
; of 6) -- the frame's STACK-BC word is no longer validated before the
; park, and the k_block_bad refusal path is gone. The park trusts the
; caller's frame like the stock kernel would.
k_block_go:
        ld a,i
        push af                     ; the crafted AF(I) word
        jp k_tick

; k_sys_read (fn 10, USR 1334): $5B00=c.  Blocking read of channel c
; (caller's half): waits until the caller's own pending bit is set, then
; returns the data byte in BC and clears the bit.  If the bit is already
; set, returns immediately without blocking.
k_sys_read:
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: YELLOW = fn 10
        push af                     ; entered (kernel side of RECV)
        ld a,6
        out ($FE),a
        pop af
        ENDIF
        ld a,($5B00)
        cp 16
        jr c,.rr1
        jp k_sys_badid
.rr1:   ld (ipc_w),a                ; channel
        ; my pending bit = 1 << k_cur, byte offset = k_cur >= 8 (31KM 4l)
        ld a,(k_cur)
        and 7
        ld c,a
        inc c
        ld a,1
.rsh:   dec c
        jr z,.rshd
        add a,a
        jr .rsh
.rshd:  ld (ipc_w+1),a              ; my bit within the byte
        ; HL = &my mask byte = ipc_mask + 2*ch + (k_cur >= 8)
        ld a,(ipc_w)
        add a,a
        ld hl,ipc_mask
        add a,l
        ld l,a
        jr nc,.rr2
        inc h
.rr2:   ld a,(k_cur)
        cp 8
        jr c,.rr3
        inc hl                      ; ids 8-15 live in the hi byte
.rr3:   ld a,(hl)
        ld d,a                  ; D = my mask byte
        ld a,(ipc_w+1)
        and d                   ; my bit set?
        jr nz,.rready           ; data available: read now, no block
        ; would block: refuse only if NOTHING else can ever run
        ; (31KN: count the wakeable too -- k_ipc_wake wakes a publish
        ; waiter whose word just cleared, e.g. MCMAIN parking on
        ; RECV 0 while the sim sits wakeable on that same channel)
        call k_cnt_run
        cp 2
        jr c,.rbusy
        ; arm the block record and suspend (as publish)
        ld a,(k_cur)
        call k_tcbhl
        ld (k_tmp),hl
        ld de,TCB_IPCC
        add hl,de
        ld a,(ipc_w)
        ld (hl),a
        ld hl,(k_tmp)
        ld de,TCB_IPCK
        add hl,de
        ld a,2                  ; read waiter
        ld (hl),a
        ld hl,(k_tmp)
        ld de,TCB_STATE
        add hl,de
        ld (hl),STATE_BLOCKED
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: BLACK = the read
        push af                     ; block ARMED (k_block_go next)
        xor a
        out ($FE),a
        pop af
        ENDIF
        jp k_block_go
.rbusy: jp k_sys_badst
.rready: ; BC = data, clear my bit in the mask byte, return
        IFDEF NMT_IPCPROBE          ; 31KJ IPC probe: GREEN = pending bit
        push af                     ; set, immediate data return
        ld a,4
        out ($FE),a
        pop af
        ENDIF
        ; HL still points at my mask byte (the .rr3 address survives:
        ; nothing between it and here clobbers HL on this path)
        ld a,(hl)
        ld d,a
        ld a,(ipc_w+1)
        cpl
        and d
        ld (hl),a               ; mask byte &= ~mybit
        ; result = data
        ld a,(ipc_w)
        ld l,a
        ld h,0
        ld de,ipc_data
        add hl,de
        ld a,(hl)
        ld c,a                  ; result
        ld b,0
        ld (k_ret),bc               ; BC = data
        xor a
        ld (k_err),a
        jp k_sys_exit
        ENDIF

; ===========================================================================
; Load/save engine (proposal-load-save.md, phase 1: read-only LOAD)
; File format = standard ROM tape blocks: [flag $00][17-byte header][parity]
; [flag $FF][payload][parity], parity = XOR of flag+payload.  Header payload:
; type(1) name[10] len(2) param1(2) param2(2).  SD via SPI ports $EB/$E7.
; ===========================================================================

; ---- USR 1364 SAVE_BAS: phase 5 (31HL) -------------------------------------
; Saves the CALLER's BASIC program (PROG..VARS-1, the stock SAVE area)
; as a .TAP file on the drive named by the file's mandatory `d:` prefix
; (31HU: the keyword path reads it from PB_DRIVE, the f$ path from the
; prefix k_find_fstr ate; the module runner no longer forces a card).  Both entry paths land here: the keyword path (SAVE "name" via
; the trampoline, inline PB_NAME) and the USR path (PB_NAMESRC=0 reads
; the name from the caller's f$).  k_name83 builds the 8.3 name and the
; extension is FORCED to "TAP" (a save always writes a .TAP file, the
; stock 10-char tape name carries no extension).  Scope: type 0 (BASIC
; program), target = the caller ($FF or own id) -- a far-target save
; needs twin-window reads (a later phase).  The module entry swt3_main
; runs in SAVE mode (k_swtmode=1): heal (= erase an existing same-name
; file first), guards, TAP build, fat_alloc, write walk, dir_make,
; verify; the probe-only phases (fsinfo snapshot, read-back walk,
; erase, net-zero) are skipped.  Module failures surface as $FF30+phase
; (the same codes as the x=23 probe).
k_sys_save:
        ld a,(PB_TARGET)
        cp $FF
        jr z,.me
        ld hl,k_cur
        cp (hl)
        jp nz,k_sys_badst           ; caller-only (far targets: later)
.me:    ld a,(PB_TYPE)
        ld (k_ldtype),a             ; 1e: stage the type for swt3 phase 6
                                    ; (2/3 = DATA numeric/char, phase C)
        ld a,(PB_START)             ; 1e: CODE start / the DATA array data
        ld l,a                      ; pointer ride along; 10a: a BASIC
        ld a,(PB_START+1)           ; save stages the auto-start LINE
        ld h,a                      ; number (the descriptor param1 the
        ld (k_ldstart),hl           ; stock SA-LINE put there)
        ld a,(PB_LEN)
        ld l,a
        ld a,(PB_LEN+1)
        ld h,a
        ld (k_ldlen),hl
        ld a,(PB_TYPE)
        cp 2
        jr c,.tyok                  ; BASIC/CODE: no array name letter
        ld a,(PB_ANAME)             ; 1e phase C: the DATA save carries
        ld (k_datnm),a             ; the array's name letter for the
                                    ; header param1 hi + the load engine
        ; 10a: k_ldstart doubles as the BASIC auto-start line (the
        ; keyword path's descriptor param1 from SA-LINE).  ONLY the
        ; keyword path stages a valid value there; the f$/USR path's
        ; PB_START is the CODE start cell -- dead for BASIC, and a
        ; stale value (the shared $5B02 plate cell) must never become
        ; an unintended auto-start: default it to the stock $8000.
        ld a,(PB_TYPE)
        or a
        jr nz,.asok
        ld a,(PB_NAMESRC)
        or a
        jr nz,.asok
        ld hl,$8000
        ld (k_ldstart),hl
.asok:
.tyok:  ld a,(PB_NAMESRC)
        or a
        jr nz,.inline
        IFDEF NMT_TRACE
        jp k_sys_badname            ; TRACE: the f$ scan is stripped
        ELSE
        call k_find_fstr            ; filename from the caller's f$ (31HU:
        jr nc,.fok                  ; the mandatory d: prefix is eaten
        cp ERR_NODRIVE              ; inside; CF + A = the refusal code)
        jp z,k_sys_nodrive
        jp k_sys_badname
.fok:
        ENDIF
        jr .go
.inline:
        ld de,PB_NAME               ; k_name_arg: DE = src, HL = len (the
        ld hl,10                   ; trampoline leaves a 10-char name
        call k_name_arg            ; at PB_NAME; byte 10 is a 0 sentinel
        jp c,k_sys_badname         ; we never read; 6aa: the trim + the
                                    ; 8-char gate + the forced TAP
                                    ; extension all live there now)
        ld a,(PB_DRIVE)             ; 31HU: the keyword path's d: prefix
        ld (k_fdrive),a             ; (drv_parse put it in the plate)
.go:    IFDEF NMT_TRACE
        ld a,ERR_NOSYS
        jp k_sys_fail
        ELSE
        ld hl,k_name+8              ; force the .TAP extension (31HL):
        ld (hl),'T'                ; the stock tape name has none
        inc hl
        ld (hl),'A'
        inc hl
        ld (hl),'P'
        ld a,1
        ld (k_swtmode),a            ; SAVE mode: probe phases skip
        ld a,255
        ld (k_swtcut),a             ; every phase runs
        ld a,(k_fdrive)             ; 31HU: the name's d: drive selects
        call k_drvsel               ; the card (k_modrun saves/restores
        ld hl,swt3_main             ; k_sdcs across the module run)
        jp k_modrun                 ; the shared x=21/22/23 module runner
        ENDIF

; ---- ERASE keyword (fn 16, 31HT) -------------------------------------------
; `ERASE "<name>"`: the stock P-ERASE entry evaluates the string via
; CLASS-0A and erase_stub STK-FETCHes it, so BC = length and DE = the
; body in the caller's line arrive here live (the dispatcher's 31DU
; trap-restore kills only HL).  6aa: the name goes through the unified
; TAP-only parser k_name_arg -- a trailing .TAP trimmed, the base gated
; at 8, the extension forced TAP -- so a bare `ERASE "NAME"` erases
; NAME.TAP and an explicit `ERASE "NAME.TAP"` round-trips with SAVE
; (the old 12-char cap + the copied 31HP blank-ext default block are
; retired; ERASE only ever erases .TAP files).  swt5_main then erases
; the single match on the drive named by the name's `d:` prefix (31HU:
; erase_stub's drv_parse put it in PB_DRIVE; k_sys_erase selects the
; card, the module runner no longer forces one).  BC = 0 on success; a
; silent $FF00|code failure like LOAD (code also lands in k_lasterr,
; x=7: 5 = IO, 6 = no such file, 7 = bad name).
k_sys_erase:
        ld a,b
        or c
        jp z,k_sys_badname          ; ERASE "": nothing to match
        ld l,c
        ld h,b                     ; HL = len, DE = body (live)
        call k_name_arg            ; 6aa: the unified TAP-only parser
        jp c,k_sys_badname
        IFDEF NMT_TRACE
        ld a,ERR_NOSYS
        jp k_sys_fail
        ELSE
        ld a,(PB_DRIVE)             ; 31HU: the d: prefix's drive selects
        call k_drvsel               ; the card (k_modrun saves/restores
        ld hl,swt5_main             ; k_sdcs across the module run)
        jp k_modrun
        ENDIF

; ---- CAT_TAP (fn 14, USR 1477) ---------------------------------------------
; 31HW (roadmap 1d): the CAT walkers live on PAGE 17 now -- swt6_main
; is the fn-14 fill walk (CAT_TAP / USR 1477), swt7_main the fn-15
; chunked listing (the CAT keyword), transplanted with the SD/FAT
; core into the module section (Part 3.6).  The kernel keeps the
; dispatch shims: the syscall lands here with the caller's plate
; live (slot 2), and k_modrun owns the SP/slot-7 swap plus the
; sticky k_sdcs save/restore around the walk.  Removed in the
; TRACE build: the dispatcher routes both fn 14/15 to k_sys_badid
; there.
        IFNDEF NMT_TRACE
k_sys_cat:
        ld hl,swt6_main
        jp k_modrun

k_sys_catl:
        ld a,($5BE2)          ; 31KE 4f: cursor hi $80 = the task-list
        cp $80                ; request staged by taskl_stub -> the plate
        jp z,k_catl_taskl     ; cells/TCBs are page-16 work, no module run
        ld hl,swt7_main
        jp k_modrun

; 31KE roadmap 4f: the TASK_L filler, called from k_sys_catl on the
; $80-cursor sentinel with the caller's plate live (slot 2).  Builds
; the listing in the CAT buffer ($5B00, the proven 12-byte stride:
; 11 chars + CR) -- line "<id> <STATUS>", id zero-padded to two
; digits, status priority SCREEN (the visible task) > BLOCKED >
; PAUSED > RUNNING -- for every EXISTING task in id order; FREE
; slots zero the next line slot's first byte (the exact end marker:
; MTTEST scans it).  Fill call (cursor lo 0): count -> $5BE0, cursor
; lo -> 1; done call: count := 0 so cat_tramp's .cont ret-z ends the
; statement.  The listing always has >= 1 line (the caller exists).
k_catl_taskl:
        ld a,($5BE1)          ; cursor lo: 0 = fill request, 1 = done
        or a
        jr nz,.tdone
        ld ix,KTCB            ; TCB cursor
        ld de,$5B00           ; buffer cursor
        ld b,0                ; task id
        ld c,0                ; line count
.tl1:   ld a,(ix+TCB_STATE)
        or a
        jr z,.free
        push bc
        ; the id field: two zero-padded digits
        ld a,b
        cp 10
        jr nc,.thi
        ld a,'0'
        ld (de),a
        inc de
        ld a,b
        add a,'0'
        ld (de),a
        inc de
        jr .idsp
.thi:   ld a,'1'
        ld (de),a
        inc de
        ld a,b
        sub 10
        add a,'0'
        ld (de),a
        inc de
.idsp:  ld a,' '
        ld (de),a
        inc de
        ; the status word: BLOCKED > PAUSED > SCREEN > RUNNING
        ld a,(ix+TCB_STATE)
        cp STATE_BLOCKED
        ld hl,tl_blk
        jr z,.stcp
        cp STATE_PAUSED
        ld hl,tl_pau
        jr z,.stcp
        ld a,(k_visible)
        cp b
        ld hl,tl_scr
        jr z,.stcp
        ld hl,tl_run
.stcp:  ld bc,8
        ldir
        pop bc
        ld a,$0D
        ld (de),a
        inc de
        inc c
        jr .adv
.free:  xor a                 ; the free slot's line start = the scan stop
        ld (de),a
.adv:   push bc
        ld bc,TCB_SIZE
        add ix,bc
        pop bc
        inc b
        ld a,b
        cp 16
        jr nz,.tl1
        ld a,c
        ld ($5BE0),a          ; the line count
        ld a,1
        ld ($5BE1),a          ; cursor lo := 1: the done call
        jr .ok
.tdone: xor a
        ld ($5BE0),a          ; count 0 -> .cont's ret z -> STMT-RET
.ok:    ld hl,0
        ld (k_ret),hl
        xor a
        ld (k_err),a
        jp k_sys_exit

tl_run: db "RUNNING "
tl_scr: db "SCREEN  "
tl_pau: db "PAUSED  "
tl_blk: db "BLOCKED "
        ENDIF                       ; (CAT trio TRACE strip)

; ---- LOAD_BAS (fn 13) ------------------------------------------------------
; History: 31CO stubbed USR 1354 out of the BASIC API (far mode uncured
; then: a load targeting another task, k_ldtgt != k_cur, died at stage
; 14, sector 1 cycling; callee entries near a fresh 512-crossing were
; silently vetoed, the E-marker eaten +6..+25 past the getc return).
; 31CW cured the actual defect -- the FAT32 foff 8-bit carry loss that
; read chain entries of clusters with (clu&127)>=64 at wrong offsets
; (BIGFIL 48120: 480 -> 224) -- and CELLSO 291744 completed the full
; spawn load on hardware (stage 15, parity residue 0). 31DH reinstates
; the live stub: USR 1354 is the BASIC load path again, near and far.
; Params (kept for the trampoline's contract):
; PB_TARGET (id, $FF=caller), PB_TYPE (0=BASIC,1=CODE,2/3=DATA),
; PB_START/PB_LEN (CODE), name from f$ or inline at PB_NAME
k_sys_load:
        IFDEF NMT_LOADPROBE          ; 31JT probe: white = fn 13 entered.
        ld a,7                       ; The probe mirrors the engine's stage
        out ($FE),a                  ; trace onto the border -- a total
        ENDIF                        ; freeze (DI, no ticks) leaves the
        ld a,(PB_TARGET)             ; last reached stage's colour standing.
        cp $FF
        jr nz,.tgt
        ld a,(k_cur)
.tgt:   cp 16
        jp nc,k_sys_badid
        ld (k_ldtgt),a
        call k_tcbhl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        or a
        jp z,k_sys_badst            ; target does not exist
        ld a,(PB_TYPE)
        ld (k_ldtype),a
        ld a,(PB_START)
        ld l,a
        ld a,(PB_START+1)
        ld h,a
        ld (k_ldstart),hl
        ld a,(PB_LEN)
        ld l,a
        ld a,(PB_LEN+1)
        ld h,a
        ld (k_ldlen),hl
        ld a,(PB_ANAME)             ; 1e phase C: the DATA array's name
        ld (k_datnm),a             ; letter (garbage for BASIC/CODE; the
                                    ; engine reads it only for types 2/3)
        ld a,(PB_NAMESRC)
        or a
        jr nz,.inline
        IFDEF NMT_TRACE
        jp k_sys_badname            ; TRACE: f$ fetch removed, inline only
        ELSE
        call k_find_fstr            ; filename from caller's f$ (31HU: the
        jr nc,.fok                  ; mandatory d: prefix is eaten inside;
        cp ERR_NODRIVE              ; CF + A = the refusal code)
        jp z,k_sys_nodrive
        jp k_sys_badname
.fok:
        ENDIF
        jr .go
.inline:
        ld de,PB_NAME               ; k_name_arg: DE = src, HL = len.  The
        ld hl,10                    ; trampoline leaves a 10-char inline
        call k_name_arg             ; name at PB_NAME ($5B20); byte 10 is
        jp c,k_sys_badname          ; a 0 sentinel we never read (6aa: the
                                    ; trim + the 8-char gate + the forced
                                    ; TAP extension all live there now)
        ld a,(PB_DRIVE)             ; 31HU: the keyword path's d: prefix
        ld (k_fdrive),a             ; (drv_parse put it in the plate)
.go:
        IFDEF NMT_TRACE
        ; TRACE build: the load is replaced by the one-command diagnostic
        ; (k_trace paints every step, runs the engine itself and prints
        ; the verdict); the syscall returns success so the statement loop
        ; just lands on "0 OK" afterwards.
        call k_trace
        ld hl,0
        ld (k_ret),hl
        xor a
        ld (k_err),a
        jp k_sys_exit
        ENDIF
        IFNDEF NMT_TRACE             ; (dead in the TRACE build: the whole
        ; 31HP: a bare tape-style name (no extension typed) defaults to
        ; .TAP: the SAVE side always forces .TAP onto the on-disk name,
        ; so `LOAD "NAME"` must round-trip with `SAVE "NAME"`.  k_name83
        ; fills the extension left-to-right, so a blank k_name+8 means
        ; no extension was given; an explicitly typed extension stands.
        ld hl,k_name+8
        ld a,(hl)
        cp ' '
        jr nz,.tapok
        ld (hl),'T'
        inc hl
        ld (hl),'A'
        inc hl
        ld (hl),'P'
.tapok:
        IFDEF NMT_LOADPROBE          ; 31JT probe: yellow = name staged
        ld a,6                       ; ok, drive select + module handoff
        out ($FE),a                  ; next
        ENDIF
        ; 31HW (roadmap 1d): the engine is the page-17 module swt8_main;
        ; the name's d: drive selects the card and k_modrun restores
        ; the sticky k_sdcs after the run.  Verdict: A = 0 -> k_modrun's
        ; .done (swt8 set k_ret = 0), nonzero -> k_sys_fail ($FF00|code)
        ld a,(k_fdrive)
        call k_drvsel
        ld hl,swt8_main
        jp k_modrun
        ENDIF                       ; (k_sys_load TRACE tail strip)

; ===========================================================================
; TRACE engine (NMT_TRACE builds: out/nextmt_m5.nex) ------------------------
; The one-command diagnostic requested 2026-11-20: the whole LOAD path --
; SD init, partition/BPB parse with every geometry word and raw BPB bytes,
; the root walk (every directory survivor printed with its cluster),
; the found dirent, the computed first-sector LBA, the FAT chain link,
; five controlled read experiments at that LBA, a content scan for the
; real TAP header block, and the load engine's verdict -- painted as
; human-readable text straight onto the screen.  No invisible POKE
; probes: every intermediate value is visible on the display.
;
; WHY PAINTING, NOT ROM PRINTING: no ROM print path may execute with the
; kernel banked into slot 1 (R17/R55); the trace runs inside the syscall,
; so glyphs are taken from the original 48K font at $3D00 and written
; directly into the display page's bitmap/attribute file.  The font lives
; in ROM page 13 -- the page the kernel evicts from slot 1 -- so scratch
; slot 5 holds page 13 for the whole trace ($A000 window, font at $BD00).
; Slot 2 stays on the display page (the caller is task 0, the only task
; in this build, and it is visible); slot 6 holds the display page too,
; for the cls LDIR.  k_sys_exit restores slots 5/6 from the TCB.
;
; All painters preserve every register except AF.  13 inside a string is
; a newline.  Content rows 0..20; when the screen is full a prompt waits
; on row 21 for a keystroke (ROM $02BF KEYBOARD with IY=$5C3A; the
; new-key flag is FLAGS bit 5 at $5C3B), then the screen clears and the
; trace continues.  Rows 22-23 (the editor lines) are never touched.
; ===========================================================================
        IFDEF NMT_TRACE

NMT_FONTWIN     = SCRATCH_ADR + $1D00      ; $BD00: font glyphs in slot 5

; ---- painter core ---------------------------------------------------------
; ktp_char: A = char code -> glyph at (k_trow,k_tcol); advances the cursor
; (column wrap into a newline, end-of-screen prompt+clear via ktp_nl).
ktp_char:
        push bc
        push de
        push hl
        push ix
        push iy
        cp 32
        jr c,.cl
        cp 127
        jr c,.ok
.cl:    ld a,'.'
.ok:    ld (k_byt),a
        ; attribute cell $5800 + row*32 + col := $38
        ld a,(k_trow)
        ld l,a
        ld h,0
        add hl,hl
        add hl,hl
        add hl,hl
        add hl,hl
        add hl,hl             ; row*32
        ld de,$5800
        add hl,de
        ld a,(k_tcol)
        ld c,a
        ld b,0
        add hl,bc
        ld (hl),$38
        ; glyph source in the slot-5 font window
        ld a,(k_byt)
        sub 32
        ld l,a
        ld h,0
        add hl,hl
        add hl,hl
        add hl,hl             ; (c-32)*8
        ld de,NMT_FONTWIN
        add hl,de             ; HL = glyph
        ; bitmap base: D = $40 + (row>>3)*8, E = (row&7)*$20 + col
        ld a,(k_trow)
        ld b,a
        and 7
        add a,a
        add a,a
        add a,a
        add a,a
        add a,a               ; (row&7)*32
        ld c,a
        ld a,(k_tcol)
        add a,c
        ld e,a
        ld a,b
        rrca
        rrca
        rrca
        and 3
        add a,a
        add a,a
        add a,a               ; (row>>3)*8
        add a,$40
        ld d,a                ; DE = bitmap address of glyph line 0
        ld b,8
.gl:    ld a,(hl)
        ld (de),a
        inc hl
        inc d
        djnz .gl
        ; advance the cursor
        ld hl,k_tcol
        inc (hl)
        ld a,(hl)
        cp 32
        jr c,.adv
        xor a
        ld (k_tcol),a
        call ktp_nl
.adv:   pop iy
        pop ix
        pop hl
        pop de
        pop bc
        ret

; ktp_nl: newline.  Row 21 reached: prompt on row 21, wait for a key,
; clear, restart at row 0.
ktp_nl:
        push af
        push bc
        push de
        push hl
        xor a
        ld (k_tcol),a
        ld a,(k_trow)
        inc a
        cp 21
        jr nc,.full
        ld (k_trow),a
        jr .d
.full:  ld a,21
        ld (k_trow),a
        ld hl,ts_more
        call ktp_s
        call k_waitkey
        call ktp_cls
        xor a
        ld (k_trow),a
.d:     pop hl
        pop de
        pop bc
        pop af
        ret

; ktp_s: HL = 0-terminated text (13 = newline)
ktp_s:
        push af
        push hl
.l:     ld a,(hl)
        or a
        jr z,.d
        cp 13
        jr nz,.c
        call ktp_nl
        jr .n
.c:     call ktp_char
.n:     inc hl
        jr .l
.d:     pop hl
        pop af
        ret

; ktp_hex8: A -> two hex digits
ktp_hex8:
        push af
        push bc
        push de
        push hl
        push af
        rrca
        rrca
        rrca
        rrca
        call .nb
        pop af
        call .nb
        pop hl
        pop de
        pop bc
        pop af
        ret
.nb:    and $0F
        cp 10
        jr c,.dg
        add a,'A'-10
        jr .pr
.dg:    add a,'0'
.pr:    call ktp_char
        ret

; ktp_hex16: HL -> four hex digits (HL preserved)
ktp_hex16:
        push hl
        ld a,h
        call ktp_hex8
        ld a,l
        call ktp_hex8
        pop hl
        ret

; k_sub3: (k_dv) -= (k_pw); CF = 1 leaves (k_dv) unchanged (restore)
k_sub3:
        ld a,(k_pw)
        ld c,a
        ld a,(k_dv)
        sub c
        ld (k_dv),a
        ld a,(k_pw+1)
        ld d,a
        ld a,(k_dv+1)
        sbc a,d
        ld (k_dv+1),a
        ld a,(k_pw+2)
        ld e,a
        ld a,(k_dv+2)
        sbc a,e
        ld (k_dv+2),a
        ret nc
        ld a,(k_dv)
        add a,c
        ld (k_dv),a
        ld a,(k_dv+1)
        adc a,d
        ld (k_dv+1),a
        ld a,(k_dv+2)
        adc a,e
        ld (k_dv+2),a
        scf
        ret

; ktp_dec: (k_dv) 3 bytes LE -> decimal text (24-bit; a six-digit-group
; overflow beyond 9 prints '?')
ktp_dec:
        push bc
        push de
        push ix
        ld ix,kt_p10
        ld a,1
        ld (k_zsup),a
        ld b,7                        ; 10^6 .. 10^0 (units included!)
.dgt:   xor a
        ld (k_cnt),a
        ld a,(ix+0)
        ld (k_pw),a
        ld a,(ix+1)
        ld (k_pw+1),a
        ld a,(ix+2)
        ld (k_pw+2),a
.subl:  call k_sub3
        jr c,.dgn
        ld a,(k_cnt)
        inc a
        ld (k_cnt),a
        jr .subl
.dgn:   ld a,(k_zsup)
        or a
        jr z,.pr
        ld a,(k_cnt)
        or a
        jr z,.nxt
        xor a
        ld (k_zsup),a
.pr:    ld a,(k_cnt)
        cp 10
        jr c,.dg
        ld a,'?'
        jr .pc
.dg:    add a,'0'
.pc:    call ktp_char
.nxt:   inc ix
        inc ix
        inc ix
        djnz .dgt
        ld a,(k_zsup)
        or a
        jr z,.dd
        ld a,'0'
        call ktp_char
.dd:    pop ix
        pop de
        pop bc
        ret

; ktp_dec16a: A = byte -> decimal text
ktp_dec16a:
        push hl
        ld (k_dv),a
        xor a
        ld (k_dv+1),a
        ld (k_dv+2),a
        call ktp_dec
        pop hl
        ret

; ktp_dec16: HL = 16-bit value -> decimal text
ktp_dec16:
        push af
        push hl
        ld a,l
        ld (k_dv),a
        ld a,h
        ld (k_dv+1),a
        xor a
        ld (k_dv+2),a
        call ktp_dec
        pop hl
        pop af
        ret

; kp_csec: the current k_csec as decimal text
kp_csec:
        push af
        ld a,(k_csec)
        ld (k_dv),a
        ld a,(k_csec+1)
        ld (k_dv+1),a
        ld a,(k_csec+2)
        ld (k_dv+2),a
        call ktp_dec
        pop af
        ret

; ktp_dump8: DE = source: 8 bytes as "xx xx .. " (DE preserved)
ktp_dump8:
        push bc
        push de
        ld b,8
.l:     ld a,(de)
        call ktp_hex8
        ld a,' '
        call ktp_char
        inc de
        djnz .l
        pop de
        pop bc
        ret

; ktp_cls: clear the display page (bitmap zero, attrs $38) through slot 6
ktp_cls:
        push af
        push bc
        push de
        push hl
        nextreg COPY_SLOT+$50, PAGE_DISPLAY
        ld hl,$C000
        ld (hl),0
        ld de,$C001
        ld bc,$17FF
        ldir
        ld hl,$D800
        ld (hl),$38
        ld de,$D801
        ld bc,$2FF
        ldir
        pop hl
        pop de
        pop bc
        pop af
        ret

; k_waitkey: block until a fresh key strike (KEYBOARD $02BF, IY = $5C3A,
; new-key flag FLAGS bit 5; cleared here because nothing else consumes
; keys while the kernel runs the syscall), then a counted debounce.
k_waitkey:
        push af
        push bc
        push iy
        nextreg $52, PAGE_DISPLAY
        ld iy,$5C3A
        res 5,(IY+$01)
.w:     call $02BF
        bit 5,(IY+$01)
        jr z,.w
        res 5,(IY+$01)
        pop iy
        pop bc
        pop af
        push bc
        push de
        ld b,40
.dly:   ld de,$2000
.d2:    dec de
        ld a,d
        or e
        jr nz,.d2
        djnz .dly
        pop de
        pop bc
        ret

; ---- trace helpers ---------------------------------------------------------
; kt_setx: k_csec := the target's first sector (k_tsec)
kt_setx:
        push af
        push hl
        ld hl,(k_tsec)
        ld (k_csec),hl
        ld a,(k_tsec+2)
        ld (k_csec+2),a
        pop hl
        pop af
        ret

; kt_inc1: k_csec += 1 (16-bit lo with carry into byte 2)
kt_inc1:
        push af
        push hl
        ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l                    ; INC HL leaves flags alone
        jr nz,.d
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.d:     pop hl
        pop af
        ret

; kt_dec1: k_csec -= 1 (borrow one level into byte 1; sufficient unless
; the LBA lo word starts at $0000 -- the load engine's run-in has the
; same documented caveat)
kt_dec1:
        push af
        push hl
        ld a,(k_csec)
        or a
        jr nz,.lo
        ld a,(k_csec+1)
        dec a
        ld (k_csec+1),a
        ld a,$FF
        ld (k_csec),a
        jr .d
.lo:    ld a,(k_csec)
        dec a
        ld (k_csec),a
.d:     pop hl
        pop af
        ret

; kt_rd: read k_csec; on error print "RDERR S=<lba>" and return with CF=1
kt_rd:
        call sd_read_ksec
        ret nc
        push af
        ld hl,ts_rderr
        call ktp_s
        call kp_csec
        call ktp_nl
        pop af
        ret

; kt_test16: 16 bytes of k_secbuf as two hex lines
kt_test16:
        push de
        ld de,k_secbuf
        call ktp_dump8
        call ktp_nl
        ld de,k_secbuf+8
        call ktp_dump8
        call ktp_nl
        pop de
        ret

; kt_verdict: the word at k_secbuf+0 against $0013 (the TAP header-block
; length word): "W=hhhh 0013 HIT" or "W=hhhh MISS"
kt_verdict:
        push de
        push hl
        ld hl,ts_w
        call ktp_s
        ld a,(k_secbuf)
        ld l,a
        ld a,(k_secbuf+1)
        ld h,a
        call ktp_hex16
        ld de,$0013
        or a
        sbc hl,de
        ld hl,ts_miss
        jr nz,.v
        ld hl,ts_hit
.v:     call ktp_s
        call ktp_nl
        pop hl
        pop de
        ret

; kt_slide: look for 13 00 00 00 across the whole of k_secbuf; every hit
; prints "F=<lba> O=<off>" and bumps the hit counter (k_hits)
kt_slide:
        push bc
        push de
        push hl
        push ix
        ld ix,k_secbuf
        ld bc,509
.sl:    ld a,(ix+0)
        cp $13
        jr nz,.adv
        ld a,(ix+1)
        or a
        jr nz,.adv
        ld a,(ix+2)
        or a
        jr nz,.adv
        ld a,(ix+3)
        or a
        jr nz,.adv
        ; hit: LBA (k_csec) + in-sector offset
        push ix
        pop hl
        ld de,k_secbuf
        and a
        sbc hl,de               ; offset 0..508
        push hl
        ld hl,ts_f
        call ktp_s
        call kp_csec
        ld hl,ts_o
        call ktp_s
        pop hl
        call ktp_dec16
        call ktp_nl
        ld hl,(k_hits)
        inc hl
        ld (k_hits),hl
.adv:   inc ix
        dec bc
        ld a,b
        or c
        jr nz,.sl
        pop ix
        pop hl
        pop de
        pop bc
        ret

; kt_rootsec: k_csec := the root directory's first sector (FAT32 only)
kt_rootsec:
        push af
        push hl
        ld a,(k_rootclu)
        ld (k_cclu),a
        ld a,(k_rootclu+1)
        ld (k_cclu+1),a
        ld a,(k_rootclu+2)
        ld (k_cclu+2),a
        call k_csec_calc
        pop hl
        pop af
        ret

; kt_pname: the 11-byte 8.3 target in k_name
kt_pname:
        push af
        push hl
        push bc
        ld hl,k_name
        ld b,11
.l:     ld a,(hl)
        call ktp_char
        inc hl
        djnz .l
        pop bc
        pop hl
        pop af
        ret

; kt_sector: the 16 entries of the (already read) k_secbuf.  Every
; survivor is printed RAW (11 name bytes, on-disk case -- lowercase
; card contents show as lowercase) with " C=" cluster and " SZ=" size;
; the entry matching k_name (case-folded, exactly the engine's compare
; in k_scan_dir_sec) additionally stashes cluster/size and marks the
; line.  Returns Z = 1 when the $00 end-of-directory marker was seen.
kt_sector:
        ld ix,k_secbuf
        ld b,16
.en:    ld a,(ix+0)
        or a
        jp z,.eod
        cp $E5
        jp z,.nx
        ld a,(ix+11)
        cp $0F
        jp z,.nx
        bit 3,a
        jp nz,.nx
        ; survivor: print the raw name, IX restored afterwards
        push bc
        push ix
        ld c,11
.nm:    ld a,(ix+0)
        call ktp_char
        inc ix
        dec c
        jr nz,.nm
        pop ix                  ; IX = entry base again
        ; folded compare against k_name (HL = target, BC = entry bytes)
        ld hl,k_name
        push ix
        pop bc
        xor a
        ld (k_tmm),a
        ld e,11
.cf:    ld a,(bc)
        cp 'a'
        jr c,.cu
        cp $7B
        jr nc,.cu
        sub $20
.cu:    cp (hl)
        jr nz,.nom
        inc hl
        inc bc
        dec e
        jr nz,.cf
        ; match: stash the dirent facts
        ld a,1
        ld (k_tmm),a
        ld a,(ix+26)
        ld (k_tclu),a
        ld a,(ix+27)
        ld (k_tclu+1),a
        ld a,(ix+20)
        ld (k_tclu+2),a
        ld a,(ix+21)
        ld (k_tclu+3),a
        ld a,(ix+28)
        ld (k_tsiz),a
        ld a,(ix+29)
        ld (k_tsiz+1),a
        ld a,(ix+30)
        ld (k_tsiz+2),a
        ld a,(ix+31)
        ld (k_tsiz+3),a
        ld a,1
        ld (k_tf),a
.nom:   ; the line: " C=<clu24> SZ=<sz24>" (+ " *TARGET*" on a match)
        ld hl,ts_c
        call ktp_s
        ld a,(ix+26)
        ld (k_dv),a
        ld a,(ix+27)
        ld (k_dv+1),a
        ld a,(ix+20)
        ld (k_dv+2),a
        call ktp_dec
        ld hl,ts_sz
        call ktp_s
        ld a,(ix+28)
        ld (k_dv),a
        ld a,(ix+29)
        ld (k_dv+1),a
        ld a,(ix+30)
        ld (k_dv+2),a
        call ktp_dec
        ld a,(k_tmm)
        or a
        jr z,.pnl
        ld hl,ts_targ
        call ktp_s
.pnl:   call ktp_nl
        pop bc
.nx:    ld de,32
        add ix,de
        dec b
        jp nz,.en
        ld a,1
        or a                    ; NZ: no end marker
        ret
.eod:   xor a                    ; Z: end-of-directory marker
        ret

; ---- root walkers (trace builds use their own instrumented walk;
; k_scan_dir_sec/fat_find stay untouched for the final verdict run) ---
kt_walk32:
        push af
        push de
        ld a,(k_rootclu)
        ld (k_cclu),a
        ld a,(k_rootclu+1)
        ld (k_cclu+1),a
        ld a,(k_rootclu+2)
        ld (k_cclu+2),a
.ch:    call k_csec_calc
        ld a,(k_spc)
        ld b,a
.cs:    push bc
        call kt_rd
        jr c,.rabort
        call kt_sector
        jr z,.rdone
        call kt_inc1
        pop bc
        djnz .cs
        call k_next_cluster
        jr c,.chend
        jr .ch
.rdone: pop bc
        ld hl,ts_ceod
        call ktp_s
        jr .d
.chend: pop bc
        ld hl,ts_ceod
        call ktp_s
        jr .d
.rabort:
        pop bc
        ld hl,ts_rabr
        call ktp_s
.d:     pop de
        pop af
        ret

kt_walk16:
        push af
        push hl
        ld a,(k_rootdir)
        ld (k_csec),a
        ld a,(k_rootdir+1)
        ld (k_csec+1),a
        ld a,(k_rootdir+2)
        ld (k_csec+2),a
        ld a,(k_rootent)
        ld l,a
        ld a,(k_rootent+1)
        ld h,a
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        ld b,h
        ld c,l
.rs:    push bc
        call kt_rd
        jr c,.rabort
        call kt_sector
        jr z,.rdone
        call kt_inc1
        pop bc
        dec bc
        ld a,b
        or c
        jr nz,.rs
        pop hl
        pop af
        ret
.rdone: pop bc
        ld hl,ts_ceod
        call ktp_s
        pop hl
        pop af
        ret
.rabort:
        pop bc
        ld hl,ts_rabr
        call ktp_s
        pop hl
        pop af
        ret

; ---- k_trace: THE diagnostic (called from k_sys_load .go) ---------------
; Prereqs as left by k_sys_load: k_name = target, k_ldtgt/k_ldtype set.
k_trace:
        ; screen/slot setup + a fresh empty screen
        nextreg $52, PAGE_DISPLAY
        nextreg SCRATCH_SLOT+$50, PAGE_ROM_HI
        nextreg COPY_SLOT+$50, PAGE_DISPLAY
        call ktp_cls
        xor a
        ld (k_trow),a
        ld (k_tcol),a
        ld (k_tf),a
        ld hl,ts_hdr
        call ktp_s
        ld hl,ts_fnm
        call ktp_s
        call kt_pname
        call ktp_nl
        ; === SD INIT ===
        ld hl,ts_sdi
        call ktp_s
        call sd_init
        jr nc,.sd1
        ld hl,ts_fail
        call ktp_s
        jp kt_end
.sd1:   ld hl,ts_ok
        call ktp_s
        ld hl,ts_mode
        call ktp_s
        ld a,(k_sdhc)
        or a
        ld hl,ts_mhc
        jr nz,.md
        ld hl,ts_msc
.md:    call ktp_s
        ; === MBR / PARTITION (sector 0, the cold first read) ===
        xor a
        ld (k_csec),a
        ld (k_csec+1),a
        ld (k_csec+2),a
        call sd_read_ksec
        jr nc,.mb1
        ld hl,ts_rderr
        call ktp_s
        jp kt_end
.mb1:   ld ix,k_secbuf
        call k_bps_ok               ; Z: BPB at LBA 0 -> superfloppy
        push af                     ; verdict must survive the prints
        ld hl,ts_mbr
        call ktp_s
        pop af
        jr nz,.mbr
        ld hl,ts_super
        call ktp_s
        jp .fat
.mbr:   push ix
        ld de,450                 ; partition type at $1C2: too far for
        add ix,de                 ; an 8-bit IX offset, walk IX there
        ld a,(ix+0)
        call ktp_hex8
        ld hl,ts_lba
        call ktp_s
        ld a,(ix+4)               ; partition start LBA at $1C6: read it
        ld (k_dv),a               ; from the sector itself (k_part is
        ld a,(ix+5)               ; only set later, by fat_init)
        ld (k_dv+1),a
        ld a,(ix+6)
        ld (k_dv+2),a
        pop ix
        call ktp_dec
        call ktp_nl
.fat:   ; === FAT INIT + EVERY GEOMETRY WORD ===
        ld hl,ts_ft
        call ktp_s
        call fat_init
        ld hl,ts_ok
        jr nc,.ft1
        ld hl,ts_fail
.ft1:   call ktp_s
        ld hl,ts_ftype
        call ktp_s
        ld a,(k_fattype)
        call ktp_dec16a
        ld hl,ts_spc
        call ktp_s
        ld a,(k_spc)
        call ktp_dec16a
        ld hl,ts_rsv
        call ktp_s
        ld a,(k_secbuf+14)
        ld (k_dv),a
        ld a,(k_secbuf+15)
        ld (k_dv+1),a
        xor a
        ld (k_dv+2),a
        call ktp_dec
        ld hl,ts_nft
        call ktp_s
        ld a,(k_nfats)
        call ktp_dec16a
        ld hl,ts_rent
        call ktp_s
        ld a,(k_rootent)
        ld (k_dv),a
        ld a,(k_rootent+1)
        ld (k_dv+1),a
        xor a
        ld (k_dv+2),a
        call ktp_dec
        call ktp_nl
        ld hl,ts_fsz
        call ktp_s
        ld a,(k_fatsz)
        ld (k_dv),a
        ld a,(k_fatsz+1)
        ld (k_dv+1),a
        ld a,(k_fatsz+2)
        ld (k_dv+2),a
        call ktp_dec
        ld hl,ts_rtc
        call ktp_s
        ld a,(k_rootclu)
        ld (k_dv),a
        ld a,(k_rootclu+1)
        ld (k_dv+1),a
        ld a,(k_rootclu+2)
        ld (k_dv+2),a
        call ktp_dec
        call ktp_nl
        ld hl,ts_fst
        call ktp_s
        ld a,(k_fatstart)
        ld (k_dv),a
        ld a,(k_fatstart+1)
        ld (k_dv+1),a
        ld a,(k_fatstart+2)
        ld (k_dv+2),a
        call ktp_dec
        ld hl,ts_data
        call ktp_s
        ld a,(k_datastart)
        ld (k_dv),a
        ld a,(k_datastart+1)
        ld (k_dv+1),a
        ld a,(k_datastart+2)
        ld (k_dv+2),a
        call ktp_dec
        call ktp_nl
        ; raw BPB bytes $0B..$32 in five labelled lines (fat_init leaves
        ; the BPB sector in k_secbuf)
        ld hl,ts_bpb
        call ktp_s
        ld hl,ts_bl0
        call ktp_s
        ld de,k_secbuf+11
        call ktp_dump8
        call ktp_nl
        ld hl,ts_bl1
        call ktp_s
        ld de,k_secbuf+19
        call ktp_dump8
        call ktp_nl
        ld hl,ts_bl2
        call ktp_s
        ld de,k_secbuf+27
        call ktp_dump8
        call ktp_nl
        ld hl,ts_bl3
        call ktp_s
        ld de,k_secbuf+35
        call ktp_dump8
        call ktp_nl
        ld hl,ts_bl4
        call ktp_s
        ld de,k_secbuf+43
        call ktp_dump8
        call ktp_nl
        ; first root sector LBA (the engine-replica read test needs it)
        ld a,(k_fattype)
        cp 16
        jr z,.rs16
        call kt_rootsec
        jr .rsv
.rs16:  ld a,(k_rootdir)
        ld (k_csec),a
        ld a,(k_rootdir+1)
        ld (k_csec+1),a
        ld a,(k_rootdir+2)
        ld (k_csec+2),a
.rsv:   ld a,(k_csec)
        ld (k_rsec),a
        ld a,(k_csec+1)
        ld (k_rsec+1),a
        ld a,(k_csec+2)
        ld (k_rsec+2),a
        ; === ROOT WALK ===
        ld hl,ts_walk
        call ktp_s
        ld a,(k_fattype)
        cp 16
        jr z,.w16
        call kt_walk32
        jr .wdone
.w16:   call kt_walk16
.wdone: ld a,(k_tf)
        or a
        jr nz,.fnd
        ld hl,ts_nom
        call ktp_s
        jp kt_end
.fnd:   ld hl,ts_found
        call ktp_s
        ld a,(k_tclu)
        ld (k_dv),a
        ld a,(k_tclu+1)
        ld (k_dv+1),a
        ld a,(k_tclu+2)
        ld (k_dv+2),a
        call ktp_dec
        ld hl,ts_size
        call ktp_s
        ld a,(k_tsiz)
        ld (k_dv),a
        ld a,(k_tsiz+1)
        ld (k_dv+1),a
        ld a,(k_tsiz+2)
        ld (k_dv+2),a
        call ktp_dec
        call ktp_nl
        ; the file's first data sector (k_csec_calc over k_cclu)
        ld a,(k_tclu)
        ld (k_cclu),a
        ld a,(k_tclu+1)
        ld (k_cclu+1),a
        ld a,(k_tclu+2)
        ld (k_cclu+2),a
        ld a,(k_tclu+3)
        ld (k_cclu+3),a
        call k_csec_calc
        ld a,(k_csec)
        ld (k_tsec),a
        ld a,(k_csec+1)
        ld (k_tsec+1),a
        ld a,(k_csec+2)
        ld (k_tsec+2),a
        ld hl,ts_fsec
        call ktp_s
        ld a,(k_tsec)
        ld (k_dv),a
        ld a,(k_tsec+1)
        ld (k_dv+1),a
        ld a,(k_tsec+2)
        ld (k_dv+2),a
        call ktp_dec
        call ktp_nl
        ; the FAT chain link at the file's first cluster
        ld a,(k_tclu)
        ld (k_cclu),a
        ld a,(k_tclu+1)
        ld (k_cclu+1),a
        ld a,(k_tclu+2)
        ld (k_cclu+2),a
        ld a,(k_tclu+3)
        ld (k_cclu+3),a
        ld hl,ts_fatn
        call ktp_s
        call k_next_cluster
        jr nc,.fnc
        ld hl,ts_eoc
        call ktp_s
        jr .rdts
.fnc:   ld a,(k_cclu)
        ld (k_dv),a
        ld a,(k_cclu+1)
        ld (k_dv+1),a
        ld a,(k_cclu+2)
        ld (k_dv+2),a
        call ktp_dec
        call ktp_nl
        ; === FIVE READ EXPERIMENTS AT THE FIRST SECTOR X ===
        ; A: COLD -- fresh init, X as the first read of the session
.rdts:  ld hl,ts_ta
        call ktp_s
        call sd_init
        call kt_setx
        call kt_rd
        jr c,.tB
        call kt_test16
        call kt_verdict
        ; B: SAME2 -- the identical LBA read twice back to back
.tB:    ld hl,ts_tb
        call ktp_s
        call sd_init
        call kt_setx
        call kt_rd
        jr c,.tC
        call kt_setx
        call kt_rd
        jr c,.tC
        call kt_test16
        call kt_verdict
        ; C: WARM1 -- the banner-209 engine shape: X-1 then X
.tC:    ld hl,ts_tc
        call ktp_s
        call sd_init
        call kt_setx
        call kt_dec1
        call kt_rd
        call kt_setx
        call kt_rd
        jr c,.tD
        call kt_test16
        call kt_verdict
        ; D: RUN4 -- X-3, X-2, X-1, X sequential
.tD:    ld hl,ts_td
        call ktp_s
        call sd_init
        call kt_setx
        call kt_dec1
        call kt_dec1
        call kt_dec1
        ld b,4
.d4:    push bc
        call kt_rd
        jr c,.dab
        call kt_inc1
        pop bc
        djnz .d4
        call kt_test16
        call kt_verdict
        jr .tE
.dab:   pop bc
        ; E: JMPRL -- the engine's exact shape: fresh init, the root
        ; first sector, X-1, X (the jump from the root area to the file
        ; cluster, ~+6000 sectors here, then the one-sector run-in)
.tE:    ld hl,ts_te
        call ktp_s
        call sd_init
        ld a,(k_rsec)
        ld (k_csec),a
        ld a,(k_rsec+1)
        ld (k_csec+1),a
        ld a,(k_rsec+2)
        ld (k_csec+2),a
        call kt_rd
        jp c,.tsn                    ; far: jumps over experiment F
        call kt_setx
        call kt_dec1
        call kt_rd
        jr c,.tsn
        call kt_setx
        call kt_rd
        jp c,.tsn                    ; far: jumps over experiment F
        call kt_test16
        call kt_verdict
        ; F: FINDRUN -- the engine's EXACT sequence one step before its
        ; own run: sd_init, fat_init, a real fat_find (the root-dir walk
        ; the engine performs) and the same X-1+X run-in from its result.
        ; If F hits while the engine below fails, the corruption is in
        ; the engine's own body (k_getc stream / stage handling); if F
        ; misses too, the fat_find walk itself derails the reader state.
.tF:    ld hl,ts_tf
        call ktp_s
        call sd_init
        jr nc,.tfi
        ld hl,ts_fail
        call ktp_s
        jp .tsn
.tfi:   call fat_init
        jr nc,.tfg
        ld hl,ts_fail
        call ktp_s
        jp .tsn
.tfg:   call fat_find
        jr nc,.tff
        ld hl,ts_nom
        call ktp_s
        jp .tsn
.tff:   ld hl,(k_firstclu)
        ld (k_cclu),hl
        ld hl,(k_firstclu+2)
        ld (k_cclu+2),hl
        call k_csec_calc
        call kp_csec
        call ktp_nl
        ld hl,(k_csec)
        dec hl
        ld (k_csec),hl
        call kt_rd
        ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        call kt_rd
        jr nc,.tfw
        ld hl,ts_rderr
        call ktp_s
        jp .tsn
.tfw:   call kt_test16
        call kt_verdict
        ; === CONTENT SCAN: X-256 .. X+256 ===
.tsn:   ld hl,ts_scan
        call ktp_s
        ld hl,513
        ld (k_scanct),hl
        xor a
        ld (k_hits),a
        ld (k_hits+1),a
        ld hl,(k_tsec)                 ; scan base: X-256 (k_csec computed
        ld de,256                      ; directly; no staging via kt_setx)
        or a
        sbc hl,de
        ld (k_csec),hl
        ld a,(k_tsec+2)
        sbc a,0
        ld (k_csec+2),a
.scl:   ld hl,(k_scanct)
        ld a,h
        or l
        jr z,.scdone
        call kt_rd
        jr nc,.scok
        jr .scnx
.scok:  call kt_slide
.scnx:  call kt_inc1
        ld hl,(k_scanct)
        dec hl
        ld (k_scanct),hl
        jr .scl
.scdone:
        ld hl,ts_shits
        call ktp_s
        ld a,(k_hits)
        ld (k_dv),a
        ld a,(k_hits+1)
        ld (k_dv+1),a
        xor a
        ld (k_dv+2),a
        call ktp_dec
        call ktp_nl
        ; === THE REAL LOAD ENGINE ===
        ld hl,ts_eng
        call ktp_s
        call k_load_engine              ; verdict: k_ldstage
        nextreg SCRATCH_SLOT+$50, PAGE_ROM_HI   ; engine may have used slot 5
        ld hl,ts_stage
        call ktp_s
        ld a,(k_ldstage)
        call ktp_dec16a
        ld a,(k_ldstage)
        cp 15
        jr z,.eok
        ld hl,ts_fl2
        call ktp_s
        jr .eb
.eok:   ld hl,ts_ok
        call ktp_s
.eb:    ld de,k_secbuf                  ; whatever the last read left
        call ktp_dump8
        call ktp_nl
        ld hl,ts_lba                    ; the engine's last addressed LBA:
        call ktp_s                      ; which sector that dump came from
        call kp_csec
        call ktp_nl
        ld hl,ts_w                      ; the word the reader actually saw
        call ktp_s                      ; (stashed by the engine right after
        ld hl,(k_ret)                   ; k_getw; cross-check against the
        call ktp_hex16                  ; dump above: W=0013 with a true
        ld hl,ts_cf                     ; dump means the check should have
        call ktp_s                      ; passed -- W=0000/garb means the
        ld hl,(k_coff)                  ; buffer held something else at
        call ktp_dec16                  ; read time
        ld hl,ts_b0                     ; " B0=" -- buffer[0] snapshotted by
        call ktp_s                      ; the engine at getw time: 13 with
        ld a,(k_csinclu)                ; W=garbage = deref glitch class;
        call ktp_hex8                   ; garbage matching W = late-write
        ld hl,ts_sp                     ; " SP=" -- the engine's stack
        call ktp_s                      ; pointer at the same instant:
        ld hl,(k_tsp)                   ; FF38 rules out the push-respray
        call ktp_hex16                  ; class (sd_xchg pairs land in FBxx)
        ld hl,ts_gc                     ; "GC0=" -- inside the failing getw:
        call ktp_s                      ; each byte's returned VALUE plus
        ld a,(k_w0s)                    ; the EXACT HL getc dereferenced,
        call ktp_hex8                   ; plus the engine's own (nn) DE
        ld hl,ts_gh0                    ; answer.  GC0=13 -> W staged
        call ktp_s                      ; corrupt; GC0!=13 with H0=3958 ->
        ld hl,(k_w0h)                   ; memory truly answered garbage;
        call ktp_hex16                  ; H0!=3958 -> getc address math
        ld hl,ts_gc1
        call ktp_s
        ld a,(k_w1s)
        call ktp_hex8
        ld hl,ts_gh1
        call ktp_s
        ld hl,(k_w1h)
        call ktp_hex16
        ld hl,ts_gde
        call ktp_s
        ld hl,(k_sdes)
        call ktp_hex16
        call ktp_nl
        ld hl,ts_end
        call ktp_s
        ld hl,ts_bld                 ; banner version zone, so every
        call ktp_s                   ; screenshot names its own ROM
        call ktp_nl
kt_end: ret

; ---- trace strings --------------------------------------------------------
ts_hdr:  db 13,"NEXTMT LOAD TRACE",13,13,0
ts_fnm:  db "FILE ",0
ts_sdi:  db "SD INIT:",0
ts_ok:   db " OK",13,0
ts_fail: db " FAIL",13,0
ts_mode: db "MODE=",0
ts_mhc:  db "SDHC",13,0
ts_msc:  db "SDSC",13,0
ts_mbr:  db "LBA0 T=",0
ts_lba:  db " LBA=",0
ts_super: db "BPB-AT-0",13,0
ts_ft:   db 13,"FAT INIT:",0
ts_ftype: db "FAT",0
ts_spc:  db " SPC=",0
ts_rsv:  db " RSV=",0
ts_nft:  db " NFT=",0
ts_rent: db " RE=",0
ts_fsz:  db "FATSZ=",0
ts_rtc:  db " ROOTC=",0
ts_fst:  db "FATST=",0
ts_data: db " DATA=",0
ts_bpb:  db "BPB RAW 0B..32:",13,0
ts_bl0:  db "0B:",0
ts_bl1:  db "13:",0
ts_bl2:  db "1B:",0
ts_bl3:  db "23:",0
ts_bl4:  db "2B:",0
ts_walk: db 13,"-- ROOT WALK --",13,0
ts_c:    db " C=",0
ts_sz:   db " SZ=",0
ts_targ: db " *TARGET*",0
ts_ceod: db " END",13,0
ts_rabr: db " ABORT",13,0
ts_nom:  db "-- NO MATCH --",13,0
ts_found: db "-- FOUND C=",0
ts_size: db " SZ=",0
ts_fsec: db "FIRSTSEC=",0
ts_fatn: db "FATN=",0
ts_eoc:  db "EOC",13,0
ts_ta:   db "A COLD:",13,0
ts_tb:   db "B SAME2:",13,0
ts_tc:   db "C WARM1:",13,0
ts_td:   db "D RUN4:",13,0
ts_te:   db "E JMPRL:",13,0
ts_tf:   db "F FINDRUN:",13,0
ts_rderr: db "RDERR S=",0
ts_w:    db "W=",0
ts_hit:  db " 0013 HIT",13,0
ts_miss: db " MISS",13,0
ts_cf:   db " COFF=",0
ts_b0:   db " B0=",0
ts_sp:   db " SP=",0
ts_gc:   db 13,"GC0=",0
ts_gh0:  db " H0=",0
ts_gc1:  db " GC1=",0
ts_gh1:  db " H1=",0
ts_gde:  db " DE=",0
ts_scan: db "-- SCAN 13 00 00 00 --",13,0
ts_f:    db "F=",0
ts_o:    db " O=",0
ts_shits: db "HITS=",0
ts_eng:  db "-- ENGINE --",13,0
ts_stage: db "STAGE=",0
ts_fl2:  db " FAIL",13,0
ts_end:  db 13,"TRACE END.",13,0
ts_bld:  db "ROM V1", NMT_BD1, NMT_BD0, 0
ts_more: db "PRESS ANY KEY",0

; ---- trace data -------------------------------------------------------
k_trow:  db 0                    ; paint cursor row
k_tcol:  db 0                    ; paint cursor column
k_tf:    db 0                    ; target-found flag
k_tmm:   db 0                    ; per-entry match flag (kt_sector)
k_cnt:   db 0                    ; ktp_dec digit accumulator
k_zsup:  db 0                    ; ktp_dec leading-zero suppress
k_dv:    db 0,0,0                ; ktp_dec value (24-bit LE)
k_pw:    db 0,0,0                ; ktp_dec current power of ten
k_hits:  db 0,0                  ; scan hit count
k_scanct: db 0,0                 ; scan sectors remaining
k_tclu:  db 0,0,0,0              ; found target's first cluster (LE dword)
k_tsiz:  db 0,0,0,0              ; found target's size (LE dword)
k_tsec:  db 0,0,0,0              ; found target's first data sector (LBA)
k_rsec:  db 0,0,0,0              ; root directory first sector (LBA)
k_tsp:   dw 0                    ; SP snapshot at the stage-5 instant
                                     ; (2026-11-20: disproved -- SP=FF38,
                                     ; the per-byte sd_xchg pushes land in
                                     ; $FBxx main RAM, not kernel data)
k_w0s:   db 0                    ; crime-scene snapshot inside the stage-5
k_w0h:   dw 0                    ; getw: byte0's returned VALUE + the HL
k_w1s:   db 0                    ; getc actually dereferenced, same for
k_w1h:   dw 0                    ; byte1.  H0=3958 with W0=NN!=13 means the
                                     ; memory really answered NN at $3958;
                                     ; H0!=3958 means the getc address math
                                     ; itself is the corruption.
k_sdes:  dw 0                    ; the engine's own ld de,(k_secbuf) result
                                     ; at the same instant
kt_p10:                            ; powers of ten, 24-bit LE
        db $40,$42,$0F, $A0,$86,$01, $10,$27,$00
        db $E8,$03,$00, $64,$00,$00, $0A,$00,$00
        db $01,$00,$00              ; 10^0: WITHOUT this the units digit
                                     ; was never printed (hardware finding
                                     ; 2026-11-20: every number lost its
                                     ; last digit; SPC=16 showed "1")

        ENDIF
; ---- USR 1344 SPAWN_RUN (fn 11) -------------------------------------------

; filename from f$; creates the task and stashes the name + autorun flag in
; its TCB; k_spawn_check (tick) seeds the `LOAD "name"` command into the
; newborn's plate once it sits at its prompt and wrenches its saved PC to
; the ROM's input-line execution site ($1300) -- the child's own
; interpreter then loads and auto-runs the program (variant A).
k_sys_spawn:
        IFDEF NMT_TRACE
        ld a,ERR_NOSYS                ; removed in the TRACE variant
        jp k_sys_fail
        ELSE
        ; 31JS roadmap 4c: the TASK_N pointer-name path.  sc_task stages
        ; the evaluated filename string as a plate pointer (PB_SPSRC=2,
        ; PB_SPBODY = body, PB_SPLEN = length) instead of f$; the flag is
        ; consumed here at entry on BOTH paths (cleared the moment it is
        ; read), so a stale set can never leak into a later USR 1344 f$
        ; spawn -- sc_task is the only writer and it writes immediately
        ; before the dispatch.  The body lives in the caller's own RAM
        ; (workspace/program area, slots 2/3 of the live caller map),
        ; the same view k_find_fstr walks the caller's VARS through.
        ; Validation mirrors k_find_fstr's prefix gate exactly: a found
        ; name whose first two characters are not `d:` (d = 0/1) is
        ; ERR_NODRIVE (drv_parse's report-O class -- MTTEST's
        ; TASK_N"9:" refusal), the drive lands in k_fdrive, and 6aa's
        ; k_name_arg (the unified TAP-only parser) builds the 8.3 form
        ; from whatever remains -- trailing .TAP trimmed, base gated
        ; at 8, extension forced TAP.
        ld a,(PB_SPSRC)
        or a
        jr z,.fstr                   ; 0: today's f$ path (USR 1344)
        xor a
        ld (PB_SPSRC),a              ; consume: strictly one call per set
        ld de,(PB_SPBODY)
        ld hl,(PB_SPLEN)
        ld a,h
        or l
        jp z,k_sys_badname           ; empty name: k_find_fstr's .bad class
        ld a,(de)
        sub '0'
        cp 2
        jp nc,k_sys_nodrive          ; not a 0/1 drive digit
        ld (k_fdrive),a
        inc de
        ld a,(de)
        cp ':'
        jp nz,k_sys_nodrive          ; missing ':' -- drv_parse's report O
        inc de
        dec hl                       ; eat exactly the two prefix chars
        dec hl
        call k_name_arg             ; 6aa: the unified TAP-only parser
        jp c,k_sys_badname          ; (the old 10-char stock-copy cap
        jr .fok                    ; retired: "8.TAP" survives whole)
.fstr:  call k_find_fstr
        jr nc,.fok                  ; 31HU: same vet as load/save -- the
        cp ERR_NODRIVE              ; spawn's f$ also carries the d:
        jp z,k_sys_nodrive          ; prefix, and the drive rides along
        jp k_sys_badname            ; in the newborn's TCB_FLAGS bit 1
.fok:   call k_task_new
        jr c,.nores
        ld b,a                      ; B = new id
        push bc
        call k_tcbhl                ; HL = newborn TCB (A = id)
        ld de,TCB_LDNAME
        add hl,de
        ex de,hl
        ld hl,k_name
        ld bc,11
        ldir
        pop bc
        ld a,b
        call k_tcbhl
        ld de,TCB_FLAGS
        add hl,de                   ; 31HU: TCB_FLAGS bit 1 = the spawn's
        ld a,(k_fdrive)            ; drive -- k_spawn_check's typing walk
        or a                        ; reads it to type the seeded
        jr z,.fl0                   ; `LOAD "d:NAME.TAP"` with the right
        set 1,(hl)                  ; digit (bit 0 = visible stays the
        jr .fl1                     ; only other user)
.fl0:   res 1,(hl)
.fl1:   ld de,TCB_LDAUTO-TCB_FLAGS
        add hl,de
        ld (hl),2                   ; autorun pending: persistence counter
                                    ; (fires at +10 ticks parked in band)
        ld h,0
        ld l,b
        ld (k_ret),hl               ; BC = new task id
        xor a
        ld (k_err),a
        jp k_sys_exit
.nores: ld a,ERR_NORES
        jp k_sys_fail
        ENDIF

; ---- k_spawn_check: called from k_tick after k_ipc_wake --------------------
; Variant A (2026-11-21 bench, tools/zrcp_48k_enterbench.py on stock 48K
; ZEsarUX): when a SPAWN_RUN newborn first parks at its prompt (saved PC
; in the key-wait band $1500-$1BFF plus the KEY-INPUT
; poll page $10xx, 10N), the kernel seeds a direct command
; `LOAD "NAME.TAP"` into the newborn's plate exactly as the ROM leaves
; it after ENTER, then rewrites only the saved PC to $1300 -- the ROM's
; own "call $1B8A" site that executes a completed input line (return
; $1303 = MAIN-1).  The child's own interpreter parses the command, its
; own LOAD trampoline runs the kernel SD engine with the child as the
; calling task (the hardware-proven manual-LOAD path), and the type-0
; fixup arms NEWPPC so the statement loop auto-runs the program.
; Bench constants (typed `LOAD "hello"` + ENTER, stock 48K):
;   E_LINE buffer: EF 20 22 68 65 6C 6C 6F 22 0D 80   (LOAD $EF, not $F1)
;   CH_ADD := E_LINE, ERR_NR := $FF, NSPPC := 1, FLAGS := bit7
; The old path (engine writes into the parking child + saved-PC wrench
; to RUN $1EA1 / STMT-RET $1B76) is gone: both killed machines outright
; (phase-2 notes, 0235/0236), and the engine-into-parking-child load wrote
; through whichever live map the tick left armed (0234's bug).
        IFDEF NMT_TRACE
k_spawn_check:                       ; TRACE: no SPAWN, nothing to check
        ret
        ELSE
k_spawn_check:
        ld b,0
.sc:    ld a,b
        call k_tcbhl
        ld de,TCB_LDAUTO
        add hl,de
        ld (k_tmp),hl                ; k_tmp = (TCB)+TCB_LDAUTO here
        ld a,(hl)
        or a
        jp z,.next
        cp 16                        ; $20+ = the typing walk: skip the
        jr nc,.type                  ; park/band machinery entirely
        ; frame PC word at saved SP + 22, viewed via the slot-7 page.  HL
        ; already points at the LDAUTO field from the arm check: step it
        ; to the offsets below instead of re-deriving (TCB) from B
        ld de,TCB_PAGES+5-TCB_LDAUTO
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50,a
        ld de,TCB_SP-(TCB_PAGES+5)
        add hl,de
        ld a,(hl)
        inc hl
        ld h,(hl)
        ld l,a                      ; HL = saved SP
        ld de,22
        add hl,de
        ld de,SCRATCH_ADR-$E000
        add hl,de                    ; HL = view of the saved-PC word
        ld a,(hl)
        inc hl
        ld h,(hl)
        ld l,a                      ; HL = saved PC
        ld a,h
        ; 10N: the key-wait park is not a single PC point -- the parked
        ; child loops the statement area ($15xx-$1Bxx) AND the stock
        ; KEY-INPUT keyboard poll ($10A8-$10FF, e.g. $10A8/$10AC/$10AF/
        ; $10B4 seen in emulator traces).  With only the statement band
        ; accepted, the persistence counter resets whenever the tick's
        ; preemption sample lands in KEY-INPUT, so the arm depended on
        ; the sample beat slowly drifting into phase -- a few cycles of
        ; loop timing anywhere in the ROM re-phases it and moves (or
        ; stalls) the arm by tens of frames (10c regression: golden
        ; spawn+load failed purely from this).  Accepting the whole
        ; $10xx keyboard/editor page makes the arm deterministic: the
        ; boot's banner print never touches $10xx (PO-MSG $0C0A,
        ; dispatcher $15E6), so the 8-tick persistence still cannot
        ; trip during boot passages.  Net +4 bytes in this bank
        cp $10
        jr z,.go
        cp $15
        jr c,.rb
        cp $1C
        jr nc,.rb
        jr .go
        ; out of band while armed: restart the persistence count
.rb:    ld hl,(k_tmp)
        ld (hl),2
        jp .next                    ; 31HU: the walk grew, jr out of range
        ; in-band: persistence -- a confirmed park must sit in the key-wait
        ; band for 8 consecutive ticks; the boot's brief passages through
        ; the $15E6 print dispatcher must not trip the seed, and every
        ; out-of-band tick restarts the count above
.go:    ld hl,(k_tmp)
        inc (hl)
        ld a,(hl)
        cp 10
        jp nz,.next
        ; --- confirmed park = the boot banner wait: arm the typing walk
        ; at n=0 (state $20).  From here the child's editor itself builds
        ; everything: each keystroke rides the stock ROM keyboard path
        ; (LASTK + FLAGS2 bit 5), paced by the ROM's own consumption of
        ; the pending flag -- no editor state is ever fabricated
        ld (hl),$20
        ; fall through into the walk: the first keystroke goes out this
        ; very tick.  HL still = k_tmp here, as .type expects
        ; --- typing walk: state $20+n, one key per ROM consumption ---
        ; n: 0 = ENTER -- a sacrificial key the banner clears with.  If it
        ;    ever leaks to the editor instead, ENTER on an empty line is
        ;    harmless and leaves a fresh K-mode prompt (a character would
        ;    switch the cursor to L and break 'j'-as-LOAD, observed in
        ;    31A9 as j"HELLO.TAP");  1 = 'j' (K-mode: the ROM
        ;    turns it into the LOAD token);  2 = '"';  3 = the drive
        ;    digit '0'/'1' (31HU: TCB_FLAGS bit 1, so the seeded command
        ;    is `LOAD "d:NAME.TAP"` and the child's own drv_parse eats
        ;    it);  4 = ':';  5..12 = name[0..7]
        ;    (8.3 base; trailing spaces are skipped without a keystroke);
        ;    13 = '.';  14..16 = name[8..10] (ext);  17 = '"';
        ;    18 = ENTER, then consume
.type:  push bc
        ld a,(hl)                     ; HL = k_tmp on entry
        sub $20
        ld c,a
        or a
        jr z,.tsp
        cp 1
        jr z,.tj
        cp 2
        jr z,.tqq
        cp 3
        jr z,.tdig
        cp 4
        jr z,.tcol
        cp 13
        jr z,.tdot
        cp 17
        jr z,.tqq
        cp 18
        jr z,.tent
        ld a,c
        cp 14
        jr c,.tnb
        sub 6
        jr .tptr
.tnb:   sub 5
.tptr:  ld hl,(k_tmp)
        ld de,-11
        add hl,de                     ; HL = name base (k_tmp-11)
        ld e,a
        ld d,0
        add hl,de
        ld a,(hl)
        cp $20
        jr z,.tinc                    ; 8.3 padding: skip without a key
        jr .tgive
.tsp:   ld a,$0D                      ; sacrificial ENTER (see above)
        jr .tgive
.tj:    ld a,$EF                      ; the LOAD token itself: injected
        jr .tgive                    ; keycodes reach the editor without
                                     ; the ROM's key DECODE, so mode
                                     ; never turns 'j' into LOAD (31A9/
                                     ; 31AA hardware); the token byte
                                     ; inserts directly into the line
.tdig:  ld hl,(k_tmp)                 ; 31HU: the drive digit from
        ld de,TCB_FLAGS-TCB_LDAUTO    ; TCB_FLAGS bit 1 (set at spawn
        add hl,de                     ; from the f$ prefix)
        bit 1,(hl)
        ld a,'0'
        jr z,.tgive
        ld a,'1'
        jr .tgive
.tcol:  ld a,':'                      ; 31HU: the prefix separator
        jr .tgive
.tqq:   ld a,$22                      ; '"'
        jr .tgive
.tdot:  ld a,'.'
        jr .tgive
.tent:  ld a,$0D                      ; ENTER: the ROM executes the line
        call k_tfeed
        jr c,.td
        ld hl,(k_tmp)                 ; sequence complete: consume
        ld (hl),0
        jr .td
.tgive: call k_tfeed
        jr c,.td                      ; previous key still pending
.tinc:  ld hl,(k_tmp)
        inc (hl)
.td:    pop bc
.next:  inc b
        ld a,b
        cp 16
        jp nz,.sc
        ret

; k_tfeed: inject the keycode in A as one pending keypress into the
; spawned child's plate -- but only when the ROM has consumed the
; previous one (pending flag clear), so the sequence self-paces at the
; ROM's own typing rate.  Remaps TCB_PAGES[0] (via k_tmp = (TCB)+
; TCB_LDAUTO) into the scratch slot, then LASTK ($5C08) := A and sets
; FLAGS2 ($5C3B) bit 5 -- the stock 48K keyboard path, the same flag
; the kernel trace's k_waitkey polls at ROM $02BF.  Returns with CF set
; (nothing fed) while a key is still pending; CF clear when fed.
; Clobbers A/BC/HL; the plate stays mapped on return.
k_tfeed:
        push af
        ld hl,(k_tmp)
        ld bc,TCB_PAGES-TCB_LDAUTO
        add hl,bc
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50,a
        ld hl,SCRATCH_ADR+(FLAGS_SV-$4000)
        bit 5,(hl)                   ; Z = no key pending
        jr z,.ok
        pop af
        scf
        ret
.ok:    pop af
        ld hl,SCRATCH_ADR+(LASTK_SV-$4000)
        ld (hl),a
        ld hl,SCRATCH_ADR+(FLAGS_SV-$4000)
        set 5,(hl)
        xor a                        ; CF = 0: fed
        ret

; k_feedkey: inject the keycode in A as one pending keypress in the
; spawned child's plate.  Remaps the plate page (TCB_PAGES[0], via k_tmp
; = (TCB)+TCB_LDAUTO) into the scratch slot, then LASTK ($5C08) := A and
; FLAGS2 ($5C3B) |= $20 -- the stock 48K keyboard path (same flag the
; kernel's trace k_waitkey polls: bit 5 of (IY+$01)): the ROM's keyboard
; scan treats it as a real keystroke waiting in LASTK.  Clobbers A/HL;
; the plate stays mapped in the scratch slot on return.
k_feedkey:
        push af
        ld hl,(k_tmp)
        ld de,TCB_PAGES-TCB_LDAUTO
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50,a
        pop af
        ld hl,SCRATCH_ADR+(LASTK_SV-$4000)
        ld (hl),a
        ld hl,SCRATCH_ADR+(FLAGS_SV-$4000)
        ld a,(hl)
        or $20
        ld (hl),a
        ret
        ENDIF

; ---- filename helpers ------------------------------------------------------
; k_find_fstr: locate string variable f$ (name byte $46) in the CALLER's
; VARS; convert to 11-byte 8.3 uppercase in k_name.  31HU: the leading
; `d:` drive prefix (d = 0/1) is mandatory and eaten here, the drive
; landing in k_fdrive.  CF=1 if missing/bad with A = the code (7 =
; missing/invalid name, 8 = missing/invalid prefix).
; Removed in the TRACE build: its only callers (LOAD-from-f$ and the
; stripped SPAWN_RUN) are gone; the ROM trampoline passes inline names.
        IFNDEF NMT_TRACE
k_find_fstr:
        ld hl,(VARS_SV)             ; caller's map is active
.scan:  ld a,(hl)
        cp $80
        jr z,.nf
        cp $46                      ; f$ (string var: letter|$40, ROM L28xx)
        jr z,.found
        ; skip per NEXT-ONE (L19B8): bit5 clear = string/array (2-byte len
        ; + contents); bit5 set = numeric: bit7+bit6 = for-next (18),
        ; bit7+~bit6 = long-named (name chars + 5), else simple numeric (5).
        ; (the old bit7-first order mis-skipped simple numerics, so a VARS
        ; area with any LET x=n before f$ derailed the scan -> BADNAME)
        bit 5,a
        jr z,.sa
        bit 7,a
        jr nz,.n7
        ld de,6                     ; simple numeric: name + 5
        add hl,de
        jr .scan
.n7:    bit 6,a
        jr nz,.fn                   ; for-next: name + 18
.ll:    inc hl                      ; long-named numeric: skip name bytes
        ld a,(hl)                   ; (bit7 of each char set until last)
        rla
        jr nc,.ll
        inc hl
        ld de,5
        add hl,de
        jr .scan
.sa:    inc hl                      ; per NEXT-ONE L19D6: the length word of
        ld c,(hl)                   ; a string var holds the raw char count
        inc hl                      ; (L-STRING $2Bxx stores it verbatim); a
        ld b,(hl)                   ; string record is name + len + chars, so
        inc hl                      ; the skip is exactly 3 + len.  (The old
        add hl,bc                   ; extra +3 overshot into the next var's
        jr .scan                    ; value bytes and derailed the scan.)
.fn:    ld de,19
        add hl,de
        jr .scan
.found: inc hl
        ld c,(hl)
        inc hl
        ld b,(hl)
        inc hl                      ; HL = string start
        ex de,hl                    ; DE = src
        ld h,b
        ld l,c                      ; HL = len
        ; 31HU: the mandatory `d:` drive prefix.  The first two chars
        ; must be d = 0/1 followed by ':'; they are eaten before
        ; k_name83 sees the name, and the drive lands in k_fdrive
        ; (0/1) for the caller's card select.  A MISSING f$ keeps
        ; ERR_BADNAME (MTTEST's `save badname=FF07` survives); a found
        ; f$ without a valid prefix is ERR_NODRIVE.  CF carries the
        ; refusal with A = the code on every CF=1 exit.
        ld a,h
        or l
        jr z,.bad                   ; empty f$: no name, not a drive error
        ld a,(de)
        sub '0'
        cp 2
        jr nc,.drv                  ; not a 0/1 digit
        ld (k_fdrive),a
        inc de
        ld a,(de)
        cp ':'
        jr nz,.drv
        inc de
        dec hl                      ; eat exactly the two prefix chars
        dec hl
        call k_name_arg             ; 6aa: the unified TAP-only parser
        ret nc                      ; (a trailing .TAP trimmed, the base
                                    ; gated at 8, the extension forced
                                    ; TAP; the old 12-char raw cap could
                                    ; not carry "8.TAP" through f$)
        ld a,ERR_BADNAME
        scf
        ret
.bad:   ld a,ERR_BADNAME
        scf
        ret
.drv:   ld a,ERR_NODRIVE
        scf
        ret
.nf:    ld a,ERR_BADNAME
        scf
        ret
        ENDIF                       ; (k_find_fstr TRACE strip)

; k_name83: DE = src, HL = len -> k_name (11 bytes, 8.3 space-padded upper)
k_name83:
        push hl
        ld hl,k_name
        ld b,11
        ld a,$20
.sp:    ld (hl),a
        inc hl
        djnz .sp
        pop hl
        ld ix,k_name
        ld b,0                      ; mode: 0 = name part, 1 = extension
        ld c,0                      ; count in current part
.loop:  ld a,h
        or l
        jr z,.done
        dec hl
        ld a,(de)
        inc de
        ld (k_byt),a
        ld a,(k_byt)
        cp '.'
        jr z,.dot
        ld a,(k_byt)
        cp ' '
        jr z,.done
        ld a,(k_byt)
        cp 'a'
        jr c,.nu
        cp $7B
        jr nc,.nu
        sub $20
.nu:    ld (k_byt),a
        ld a,b
        or a
        jr nz,.ext
        ld a,c
        cp 8
        jr nc,.loop
        push hl
        push de
        ld l,a
        ld h,0
        push ix
        pop de
        add hl,de
        ld a,(k_byt)
        ld (hl),a
        pop de
        pop hl
        inc c
        jr .loop
.ext:   ld a,c
        cp 3
        jr nc,.loop
        push hl
        push de
        ld l,a
        ld h,0
        ld de,8
        add hl,de
        push ix
        pop de
        add hl,de
        ld a,(k_byt)
        ld (hl),a
        pop de
        pop hl
        inc c
        jr .loop
.dot:   ld b,1
        ld c,0
        jr .loop
.done:  ld a,(k_name)
        cp ' '
        jr z,.bad
        xor a
        ret
.bad:   scf
        ret

; ---- k_name_arg: the 6aa unified TAP-only name parser ------------------------
; DE = src, HL = len -> k_name (11-byte 8.3, extension forced TAP).
; The KERNEL-SIDE TWIN of drv_tail's validation (the ROM-side keyword
; path raises report F there; these paths must return a code instead
; -- the USR contract forbids stopping the program): a trailing `.TAP`
; (any case) is trimmed first -- every legal file on a NextMT card is
; a .TAP, and the f$ path's old 12-char raw cap could not carry
; "8.TAP" either -- then the effective name (up to the first space)
; must be 1..8 printable dotless characters, no byte >= $7F (the stock
; SA-NULL $FF null indicator refuses here as badname: the keyword
; SAVE's "R Save error" parks exactly as before).  A longer base, a
; dotted name (a non-TAP extension can never match) or a garbled one
; is ERR_BADNAME -- NEVER a silent truncation, the old hole where a
; bare 9-10 char base via USR 1344 truncated to 8 and saved under the
; wrong name.  CF=1 + A = ERR_BADNAME on refusal, CF=0 on success.
; Callers: k_find_fstr (the f$ paths of SAVE/LOAD/SPAWN), the inline
; PB_NAME paths of k_sys_save/k_sys_load (the keyword trampolines),
; k_sys_erase and the spawn inline path -- every name consumer, so
; k_name83 now has exactly ONE caller and its silent 8/3 drop is
; unreachable through the gate.
k_name_arg:
        ld a,h
        or a
        jr nz,.bad                 ; len >= 256: refuse
        ld c,l                     ; C = len (survives the suffix math)
        ld a,l
        cp 5
        jr c,.v                    ; < 5: no ".TAP" suffix possible
        ld a,l
        sub 4
        ld l,a                     ; HL = len-4 (H = 0)
        add hl,de                  ; HL = &suffix[0]; DE survives
        ld a,(hl)
        cp '.'
        jr nz,.v                   ; no suffix: validate the full name
        inc hl
        ld a,(hl)
        or $20                     ; {c, c|$20} -> lowercase: the exact
        cp 't'                     ; 2-to-1 fold, only 'T'/'t' matches
        jr nz,.v
        inc hl
        ld a,(hl)
        or $20
        cp 'a'
        jr nz,.v
        inc hl
        ld a,(hl)
        or $20
        cp 'p'
        jr nz,.v
        ld a,c
        sub 4
        ld c,a                     ; C = the trimmed length
.v:     ld b,c                     ; B = the raw length (after any trim)
        ld l,e
        ld h,d                     ; HL = the body
.s1:    ld a,(hl)
        cp ' '
        jr z,.s2                   ; a space ends the effective name
        inc hl
        djnz .s1
        jr .v2                     ; no space: eff = the raw length
.s2:    ld a,c
        sub b
        ld c,a                     ; eff = raw - remaining
.v2:    ld a,c
        or a
        jr z,.bad                  ; empty (e.g. " "): badname
        cp 9
        jr nc,.bad                 ; base > 8: badname, never truncate
        ld b,c
        ld l,e
        ld h,d
.s3:    ld a,(hl)
        cp '.'
        jr z,.bad                  ; dotted: a non-TAP ext can never match
        cp $7F
        jr nc,.bad                 ; garbled / the $FF null indicator
        inc hl
        djnz .s3
        ld l,c
        ld h,0                     ; HL = the effective length
        call k_name83              ; DE = src -> k_name
        ret c                      ; (unreachable empty-base: gated above)
        ld hl,k_name+8             ; force the extension: every NextMT
        ld (hl),'T'                ; file is a .TAP (retires the three
        inc hl                     ; copied blank-ext default blocks)
        ld (hl),'A'
        inc hl
        ld (hl),'P'
        xor a                      ; CF = 0: success
        ret
.bad:   ld a,ERR_BADNAME
        scf
        ret

; ---- target memory access ---------------------------------------------------
; k_put_tgt: A = byte, HL = dest addr ($4000-$FFFF) in task k_ldtgt.
; 31B3 rewrite: the far path is pure arithmetic.  k_rd_prog.far maps the
; child's plate ONCE at stage 12 into twin windows (slot 5 = pages[0] =
; its $4000-$5FFF, slot 6 = pages[1] = its $6000-$7FFF), so any
; $4000-$7FFF target address views as addr + $6000.  No per-byte MMU
; writes in the payload stream: the old .far remapped SCRATCH_SLOT for
; EVERY byte (a nextreg storm interleaved through getc/nextsec), and the
; 221152/221158 post-mortems show exactly the crossing-path state writes
; (k_csec inc, k_csinclu inc) being lost while the per-byte k_coff
; writes survived -- the storm is the prime suspect for the far stream
; corruption.  The stage-12 guard now also rejects $8000+ type-0 dests:
; far CODE loads beyond $7FFF would fall outside the twin windows.
k_put_tgt:
        push af                     ; park the payload byte: the
        ld a,(k_ldtgt)              ; k_cur-vs-k_ldtgt compare needs A
        ld b,a
        ld a,(k_cur)
        cp b                        ; 31B4 regression fix: 31B3 branched
        jr nz,.far                  ; on the caller's popped flags --
                                    ; near loads went .far at random and
                                    ; landed the stream at addr+$6000
        pop af
        ld (hl),a                   ; caller's own map: direct write
        ret
.far:   pop af
        ld bc,$6000                 ; twin windows: view = addr + $6000
        add hl,bc                   ; (same view math the fixup always
                                    ; used: SCRATCH_ADR - $4000).
                                    ; 31CJ: the offset pair moved DE ->
                                    ; BC. `ld de,$6000` CLOBBERED E --
                                    ; k_getc's crossing marker -- in
                                    ; every far payload iteration, so
                                    ; the 31CH/31CI consume-at-head
                                    ; branch never saw E=1 (near's
                                    ; put_tgt path touches only B --
                                    ; which is why near loads always
                                    ; refilled fine). The one consume
                                    ; that did fire in 221610/221615
                                    ; (s1=1, e=1, csec +1, o=425: the
                                    ; reset landed at call 6168's tail
                                    ; and the remaining 425 calls
                                    ; counted up clean) was a single
                                    ; fluke survival, not a trend. BC
                                    ; is free at both call sites (the
                                    ; .str loop parks it around the
                                    ; call; k_fixup_prog's path is
                                    ; post-loop) and the encoding is
                                    ; byte-neutral (01/09 same sizes as
                                    ; 11/19).
        ld (hl),a
        ret

; k_rd_prog: HL = target's PROG sysvar value
k_rd_prog:
        ld a,(k_ldtgt)
        ld b,a
        ld a,(k_cur)
        cp b
        jr nz,.far
        ld hl,(PROG_SV)
        ret
.far:   push bc
        ld a,b
        call k_tcbhl
        ld de,TCB_PAGES
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50,a
        inc hl                      ; 31B3: twin-window far writes --
        ld a,(hl)                   ; the child's pages[1] mapped into
        nextreg COPY_SLOT+$50,a     ; COPY_SLOT too, so the payload
        pop bc                      ; stream needs no MMU traffic
        ld hl,SCRATCH_ADR+(PROG_SV-$4000)
        ld a,(hl)
        inc hl
        ld h,(hl)
        ld l,a
        ret

; k_fixup_prog: after a type-0 payload lands at k_addr(=PROG), set
; VARS/E_LINE/$0D and NEWPPC/NSPPC on the target's plate
k_fixup_prog:
        ld hl,(k_dst)               ; the load BASIS (31DN: was k_addr,
        ld (k_faddr),hl             ; the post-copy cursor -- the doubling)
        ld a,(k_ldtgt)              ; 31DM witness pair: k_faddr is the
        ld b,a                      ; basis this settle used, k_ffar the
        ld a,(k_cur)               ; path (0 = near); fxel = k_faddr +
        sub b                       ; param2 + 2 by construction, and the
        ld (k_ffar),a               ; healthy VARS = k_faddr + param2 + 1
                                    ; -- 041434 hardware: faddr was
                                    ; PROG+datalen EXACTLY for both tasks
        ; VARS = PROG + param2 (program length from the tape header); if
        ; param2 is zero (non-standard writer) fall back to payload length
        ld a,(k_hdr+16)
        ld e,a
        ld a,(k_hdr+17)
        ld d,a
        ld a,e
        or d
        jr z,.uselen
        ex de,hl
        add hl,de
        jr .hv
.uselen: ld de,(k_ldlen)
        add hl,de
.hv:    inc hl                       ; stock LD-CONT (ROM $0871-$089A):
                                     ; VARS := E_LINE + param2 with the
                                     ; load basis E_LINE = PROG+1, i.e.
                                     ; VARS = PROG + param2 + 1 -- the
                                     ; single inc shared by both branches
                                     ; (was one per branch; the byte paid
                                     ; for the .rdsec corruption fix)
        ld (k_newvars),hl           ; new VARS
        ld a,(k_ldtgt)
        ld b,a
        ld a,(k_cur)
        cp b
        jr nz,.far
        ; settle exactly as stock LD-CONT does: $80 at VARS, E_LINE =
        ; VARS+1 holding $0D then $80, STKEND = VARS+3, CH_ADD = E_LINE
        ; so the running statement closes on the $0D ("0 OK", or the
        ; armed NEWPPC auto-runs).  The old home-grown pattern wrote
        ; E_LINE and the $0D AT VARS, one byte low: the line-scan read
        ; our $0D as a next-line marker and interpreted stale workspace
        ; bytes as a corrupt extra line (31AB hardware: the program
        ; loaded and auto-ran, but the last line looked truncated)
        ld hl,(k_newvars)
        ld (VARS_SV),hl
        ld (hl),$80
        inc hl
        ld (ELINE_SV),hl
        ld (CH_ADD_SV),hl
        ld (hl),$0D
        inc hl
        ld (hl),$80
        inc hl
        ld (STKEND_SV),hl
        ld a,(k_hdr+15)
        and $C0
        jr nz,.noauto
        ld a,(k_hdr+14)
        ld (NEWPPC_SV),a
        ld a,(k_hdr+15)
        ld (NEWPPC_SV+1),a
        xor a
        ld (NSPPC_SV),a
.noauto: ld hl,(ELINE_SV)             ; 31DL: witness the settled E_LINE
        ld (k_fxel),hl                ; (info x=9 returns it; compare with
        xor a                         ; the first statement's PEEK 23641:
        ret                           ; doubled already here = kernel-side
.far:   push bc                       ; adder, still sane = ROM-side)
        ld a,b
        call k_tcbhl
        ld de,TCB_PAGES
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50,a  ; plate in scratch window
        pop bc
        ; the same stock settle as the near path, through the view:
        ; sysvar words first, then the workspace bytes at the VARS area
        ld hl,(k_newvars)
        ld (SCRATCH_ADR+(VARS_SV-$4000)),hl
        inc hl                       ; HL = VARS+1
        ld (SCRATCH_ADR+(ELINE_SV-$4000)),hl
        ld (SCRATCH_ADR+(CH_ADD_SV-$4000)),hl
        inc hl
        inc hl                       ; HL = VARS+3
        ld (SCRATCH_ADR+(STKEND_SV-$4000)),hl
        ld hl,(k_newvars)
        ld de,SCRATCH_ADR-$4000
        add hl,de                   ; HL = view of the VARS byte
        ld (hl),$80
        inc hl
        ld (hl),$0D
        inc hl
        ld (hl),$80
        ld a,(k_hdr+15)
        and $C0
        jr nz,.farnoauto
        ld hl,SCRATCH_ADR+(NEWPPC_SV-$4000)
        ld a,(k_hdr+14)
        ld (hl),a
        inc hl
        ld a,(k_hdr+15)
        ld (hl),a
        ld hl,SCRATCH_ADR+(NSPPC_SV-$4000)
        xor a
        ld (hl),a
        inc hl
        ld (hl),a
.farnoauto:
        ld hl,(k_newvars)
        ld (k_addr),hl
        ld a,$0D
        call k_put_tgt              ; $0D at VARS (any target page)
        ld hl,(k_newvars)           ; 31DL witness: E_LINE = VARS+1
        inc hl
        ld (k_fxel),hl
        xor a
        ret

; ---- SPI / SD driver / FAT read core / LOAD ENGINE: MOVED TO PAGE 17 --
; 31HW (roadmap 1d): the whole FAT/SD read side (sd_xchg / sd_cmd /
; sd_init / sd_read / sd_read_ksec / sd_warmk, fat_init / fat_find,
; k_next_cluster, k_csec_calc, the k_getc / k_getw / k_nextsec
; reader, k_xor19, k_cat_sec and k_load_engine) now lives in the
; module section (Part 3.6, page 17) behind the k_modrun contract.
; What stays on page 16: the shims (k_sys_cat / k_sys_catl / the
; k_sys_load tail), the plate/fixup helpers the module calls back
; through slot 1 (k_put_tgt / k_rd_prog / k_fixup_prog), and the
; cells (k_secbuf / k_hdr / the FAT+SD cluster -- slot-1 reads,
; the proven dir_scan pattern).  NOTHING on page 16 may call the
; moved labels directly: a 16->17 crossing needs the full k_modrun
; SP/remap dance.
; ---- visible-task switch core (§9.2, minus DMA: LDIR copies) -------------
; Removed in the TRACE build: no visible switching exists there (the
; switch/kill syscalls are stubbed).
        IFNDEF NMT_TRACE
; A = target id; assumes state READY, BLOCKED or PAUSED (roadmap 2b:
; the button rotation shows blocked tasks too -- the plate swap is
; state-blind; 10b/31KN adds paused screens to the button rotation) and
; id != visible (no-op if equal).
; Clobbers AF/BC/DE/HL/IY-free; runs with interrupts off; restores the
; caller's scratch windows from TCB[k_cur] before returning.
k_do_switch:
        ld (k_swid),a
        ld a,(k_visible)
        ld (k_visold),a
        ld a,(k_swid)
        ld b,a
        ld a,(k_visible)
        cp b
        ret z                         ; already visible: success, no work
        ; pages: outgoing private (from visible TCB+32), incoming private
        ld a,(k_visold)
        call k_tcbhl
        ld de,TCB_PRIVPG
        add hl,de
        ld a,(hl)
        ld (k_outpriv),a
        ld a,(k_swid)
        call k_tcbhl
        ld de,TCB_PRIVPG
        add hl,de
        ld a,(hl)
        ld (k_inpriv),a
        ; --- copy 1: display page 10 -> outgoing private page (§9.2) ---
        nextreg SCRATCH_SLOT+$50, PAGE_DISPLAY
        ld a,(k_outpriv)
        nextreg COPY_SLOT+$50, a
        ld hl,SCRATCH_ADR
        ld de,$C000
        ld bc,$2000
        ldir
        ; --- copy 2: incoming private page -> display page 10 ---
        ld a,(k_inpriv)
        nextreg SCRATCH_SLOT+$50, a
        nextreg COPY_SLOT+$50, PAGE_DISPLAY
        ; THE FIX, ported to all builds (2026-11-16kk/mm/nn, review
        ; F3): sanitize the incoming plate error book BEFORE copy 2
        ; installs the page as page 10 content.  2127/2135 proved the
        ; pair (ERR_NR $0B / FLAGS $C4) on a lived-in plate derails the
        ; switch; the genuinely dirty half is the PENDING ERR_NR
        ; ($0B = report 12, "C Nonsense in BASIC") -- $C4 is a healthy
        ; running-program FLAGS, not residue.
        ; 2026-11-17 correction 1: ERR_NR is wiped to $FF ('OK'-1,
        ; LINE-SCAN's no-error value), NOT $00 -- $00 is the code
        ; REPORT-1 raises, i.e. a pending "1 NEXT without FOR".
        ; 2026-11-17 correction 2: FLAGS is NOT wiped at all.  FLAGS
        ; bit 7 signals "running program" (LINE-SCAN RES 7 = syntax
        ; checking, LINE-RUN SET 7 = running); zeroing it on the
        ; incoming plate ends the newly visible task's line mid-loop:
        ; the interpreter drops to MAIN-4, prints the pending report
        ; and stops at the prompt ("0 OK" with the ERR_NR=$FF seed,
        ; "1 NEXT without FOR" with the old $00 seed).  A mid-run
        ; incoming task keeps its own FLAGS verbatim.
        ld a,$FF
        ld (SCRATCH_ADR+$1C3A),a     ; ERR_NR := 'OK'-1: no error pending
        ld hl,SCRATCH_ADR
        ld de,$C000
        ld bc,$2000
        ldir
        ; --- visibility bytes (R58/R59) ---
        ld a,1
        ld ($C000+VIS_BYTE_OFF),a   ; incoming: live on page 10 now
        ld a,(k_outpriv)
        nextreg SCRATCH_SLOT+$50, a
        xor a
        ld (SCRATCH_ADR+VIS_BYTE_OFF),a    ; outgoing: parked
        ; --- TCB updates (R7): slot-2 entry + visible flag ---
        ld a,(k_visold)
        call k_tcbhl
        ld de,TCB_PAGES
        add hl,de
        ld a,(k_outpriv)
        ld (hl),a                   ; outgoing slot 2 = private page again
        dec hl
        res 0,(hl)                  ; visible flag off
        ld a,(k_swid)
        call k_tcbhl
        ld de,TCB_PAGES
        add hl,de
        ld (hl),PAGE_DISPLAY         ; incoming slot 2 = display page
        dec hl
        set 0,(hl)                   ; visible flag on
        ; 31FH: the k_fxpg arming is RETIRED -- k_sys_exit's tail now
        ; re-applies the caller's own TCB PAGES[0] unconditionally
        ; (see there). The switch above already wrote the correct
        ; PAGES[0] for BOTH the outgoing (private page) and the
        ; incoming (display) task, so the TCB is complete and no
        ; armed-global byte is needed: it could go stale across tasks
        ; and blocked syscalls, and a stale consume remapped a
        ; returning task's live slot 2 onto a foreign plate.
        ld a,(k_swid)
        ld (k_visible),a
        ret
        ENDIF

; ---- roadmap 2c: the task-id corner flash ----------------------------
; 31JQ DESIGN (pmark's simplification, after the 31JN-31JP witness
; hunt pinned the stuck id on arms sampling already-painted corners):
; a DRIVE-button switch (k_tick .bhit) overwrites the lower right
; corner (line 23, col 31: pixels $50FF..$57FF, attr $5AFF) with the
; task's id char (0-9/A-F, single glyph, no prefix) for 0.5 s (25
; ticks), then writes the corner's saved 8 pixel + 1 attr bytes
; (k_cidsav, 9 bytes) back. THE BUTTON IS BLOCKED WHILE THE FLASH
; IS ACTIVE: .bfire refuses to scan while k_cidcnt != 0, so a press
; during the flash does nothing at all (a held press is capped and
; cannot fire at expiry either). That removes every button-path edge
; case in one stroke: a flash can never be armed while one is
; mid-air, so .bhit needs no unflash of the old screen, no arm can
; sample a poisoned corner, and the plate-restore only ever runs
; from the tick. The id is REPAINTED every tick (the visible task
; keeps running and updating the screen underneath -- the repaint
; keeps the id on top).
; THE ONE EDGE LEFT: a SYSCALL switch (USR 1274) can still change
; k_visible mid-flash; the flashed screen is then parked on task
; k_cid's private plate. k_cid_tick detects the mismatch and calls
; k_cid_unflash, which restores the corner to that plate through
; scratch slot 5 (TCB PAGES[0]); if the task died in the meantime
; (kill, reap, or the rst9 wipe) its plate is gone and only the
; counter is cancelled. All routines run in k_tick context with
; slot 2 = the display page. The glyphs come from the 48K ROM font
; on PAGE_ROM_HI (page 13) -- NOT at $3D00 in slot 1: during k_tick
; slot 1 holds the KERNEL bank, whose bytes past the kernel end are
; zeros (31JK read them and painted blank glyphs). k_cid_paint maps
; page 13 into scratch slot 5 and reads the glyphs through the font
; window at K_CID_FONT, with the (c-$20)*8 offset built as a 16-bit
; product (31JL's 8-bit product turned id 10 into '!'). No slot-5
; restore is needed: every call site runs before the resume path,
; which always re-maps slot 5 from the picked task's TCB.
K_CID_FONT      = SCRATCH_ADR + $1D00      ; $BD00: font glyphs in slot 5
k_cid_save:
        ld hl,$50FF
        ld de,k_cidsav
        ld b,8
.srow:  ld a,(hl)
        ld (de),a
        inc de
        inc h
        djnz .srow          ; 8 inc h: $50FF->$57FF, the scanline column
        ld a,($5AFF)
        ld (k_cidsav+8),a
        ret

k_cid_restore:
        xor a
        ld (k_cidcnt),a
        ld hl,k_cidsav
        ld d,$50
        ld e,$FF
        ld b,8
.rrow:  ld a,(hl)
        ld (de),a
        inc hl
        inc d              ; next scanline (+$100)
        djnz .rrow
        ld a,(k_cidsav+8)
        ld ($5AFF),a
        ret

; k_cid_unflash: called only from k_cid_tick, with k_cidcnt != 0 and
; k_cid != k_visible (a syscall switch parked the flashed screen on
; task k_cid's private plate). Clobbers AF/BC/DE/HL (k_tick context,
; all free).
k_cid_unflash:
        xor a
        ld (k_cidcnt),a       ; cancel the flash whatever follows
        ld a,(k_cid)
        ld e,a
        call k_tcbhl          ; HL = TCB[k_cid]
        push hl
        ld de,TCB_STATE
        add hl,de
        ld a,(hl)
        pop hl
        or a
        ret z                 ; task died (kill/reap/rst9 wipe): its
                              ; plate is freed -- nothing to restore
        ld de,TCB_PAGES       ; PAGES[0] = the plate page
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50,a   ; slot 5 := the flashed screen
        ld hl,k_cidsav
        ld d,$B0              ; $B0FF: col 31 in the plate window
        ld e,$FF
        ld b,8
.urow:  ld a,(hl)
        ld (de),a
        inc hl
        inc d                 ; next scanline (+$100)
        djnz .urow
        ld a,(k_cidsav+8)
        ld (SCRATCH_ADR-$4000+$5AFF),a
        ret

k_cid_paint:
        nextreg SCRATCH_SLOT+$50, PAGE_ROM_HI   ; font: page 13 in slot 5
        ld a,(k_cid)       ; the id char (0-9, A-F)
        cp 10
        jr c,.dg
        add a,'A'-'0'-10
.dg:    add a,'0'
        sub $20
        ld l,a
        ld h,0
        add hl,hl
        add hl,hl
        add hl,hl          ; HL = (char-$20)*8, 16-bit: ids 10-15 need
        ld de,K_CID_FONT   ; the high bits ('A' = $108, not $08 -> '!')
        add hl,de          ; HL = the char's 8 glyph rows
        ld d,$50
        ld e,$FF           ; DE = $50FF: scanline 0 of line 23, col 31
        ld b,8
.prow:  ld a,(hl)
        ld (de),a
        inc hl
        inc d              ; next scanline (+$100)
        djnz .prow
        ld a,$47           ; bright white ink on black paper (31JK's
        ld ($5AFF),a       ; $0F was paper 1 = BLUE)
        ret

k_cid_tick:
        ld a,(k_visible)
        ld e,a
        ld a,(k_cid)
        cp e
        jr z,.tok
        jp k_cid_unflash   ; visible changed under the flash (syscall
                           ; switch): restore the corner on the flashed
                           ; screen's plate, then cancel the flash
.tok:   ld a,(k_cidcnt)
        dec a
        ld (k_cidcnt),a
        jp nz,k_cid_paint
        jp k_cid_restore

; common exit: restores everything the dispatcher pushed, then the stub's
; AF becomes the returned flags: success = caller's AF verbatim, error =
; carry set and A = code.  BC = result (R65).  Scratch windows 5/6 go back
; to the caller's map before the ROM return.
k_sys_exit:
        pop iy
        pop ix
        exx
        pop hl
        pop de
        pop bc
        exx
        ex af,af'
        pop af
        ex af,af'
        pop hl
        pop de
        pop bc
        ld a,(k_cur)                ; caller's slot-5/6 pages from its TCB
        call k_tcbhl
        ld de,TCB_PAGES+3           ; +27 = slot-5 page
        add hl,de
        ld a,(hl)
        nextreg SCRATCH_SLOT+$50, a
        inc hl
        ld a,(hl)
        nextreg COPY_SLOT+$50, a
        ld bc,(k_ret)
        ld a,(k_err)
        or a
        jr z,.ok
        pop af                       ; discard caller AF (error path: A
        scf                          ; becomes the code, R31)
        ld a,(k_err)
        jr .fxdlv
.ok:    pop af                       ; caller's AF verbatim
.fxdlv:
        ; 31FH: the slot-2 exit fixup is now SELF-CORRECTING: re-apply
        ; the caller's OWN TCB PAGES[0] unconditionally as the final
        ; $52 write before k_sysret. The TCB is the single source of
        ; truth -- k_do_switch maintains PAGES[0] on every visibility
        ; change (outgoing: its private page; incoming: the display),
        ; the factory sets it at birth -- so the returning task can
        ; never be remapped onto a foreign plate by a stale global
        ; fixup byte: the old k_fxpg dance armed by one task's switch
        ; could leak across a blocked syscall and be consumed by
        ; ANOTHER task's exit, silently repainting that task's live
        ; slot 2 (the 042225 class: a plate reading healthy through
        ; the TCB while the live execution ran elsewhere). No global
        ; state, no arming, no consume -- just the truth.
        push af
        push de
        push hl
        ld a,(k_cur)
        call k_tcbhl
        ld de,TCB_PAGES
        add hl,de
        ld a,(hl)
        nextreg $52,a               ; the FINAL slot-2 write before k_sysret
        pop hl
        pop de
        pop af
        IFDEF NMT_LOADPROBE          ; 31JU probe V2: magenta = the syscall
        push af                      ; is exiting (caller AF parked; CF
        ld a,3                       ; survives push/pop/out).  A total
        out ($FE),a                  ; freeze with this standing = the
        pop af                       ; hang is NOT inside a syscall
        ENDIF
        jp K_SYSRET_ROM

; NMT_DIAG only: hardware-visible self-test without typing (screens are
; the only sensor on a real machine). The hook runs from k_tick between
; k_pick and the incoming slot mapping, so scratch slots 5/6 are free to
; clobber -- the mapping block rewrites them from the incoming TCB right
; after the hook returns.
;   * EVERY tick: paint the incoming task's live screen page, screen row 0
;     (see kd_paint): cell(0,id) = that task's FRAMES low byte, cell(0,31)
;     = the global kernel tick counter -- on the visible screen these
;     stripes move continuously; on each task's private screen the same
;     cells freeze (they only move during their own slices)
;   * EVERY tick: kd_paint10 paints kernel scheduler state onto the
;     shared display page row 3 (see kd_paint10)
; The machine boots with exactly ONE task (task 0) -- the only other
; tasks are the ones the user creates by typing USR 1264, reproducing
; the failing sequence while the trace panel shows what the kernel does.

; HL = KTCB + A*48 (as M1; A destroyed)
k_tcbhl:
        ld l,a
        add a,a
        add a,l                      ; A = id*3
        ld l,a
        ld h,0
        add hl,hl                    ; id*6
        add hl,hl                    ; id*12
        add hl,hl                    ; id*24
        add hl,hl                    ; id*48
        ld de,KTCB
        add hl,de
        ret

; --------------------------- kernel data ----------------------------------
k_cur:       db 0                    ; currently running task id
k_visible:   db 0                    ; visible task id
k_visold:    db 0                    ; outgoing visible during a switch
k_err:       db 0                    ; 0 = ok, else R31 code
k_lasterr:   db 0                    ; sticky last error code (INFO x=7);
                                     ; only k_sys_fail writes it
k_ldstage:   db 0                    ; LOAD engine checkpoint trace (the M5
                                     ; k_trace verdict reads it; the 31DG
                                     ; standard build has no x=21 readout)
k_ret:       dw 0                    ; BC result staging
k_fxel:      dw 0                    ; 31DL: E_LINE as k_fixup_prog left it
k_faddr:     dw 0                    ; 31DM: basis the fixup settled from
k_ffar:      db 0                    ; 31DM: fixup path flag, 0 = near
k_dst:       dw 0                    ; 31DN: the .dstr load basis (k_addr
                                    ; doubles as the .str copy cursor)
k_pltab:                             ; 31DQ: x=15 sub-index 0-8 sysvars
        dw CH_ADD_SV,NEWPPC_SV,NSPPC_SV,ELINE_SV,WORKSP_SV
        dw STKEND_SV,VARS_SV,PROG_SV,$5C3D ; (last: ERR_SP, no _SV label)
k_dumpruns:  db 0                    ; 31DT: x=16 witness call count
                                     ; (info x=9; the double-settle witness)
k_tickw:     db 0                    ; 31EE (RETIRED 31GB): was the
                                    ; rotating tick-history line picker
                                     ; selector (bit 0-2 = the sample line)
k_iw:        dw 0                    ; 31FK: the RESUME GUARD's death
             dw 0                    ;   marker: the refused landing PC,
             db 0                    ;   the SP it would have resumed at,
             db 0,0,0                ;   $FF = a walker was reaped (boot)
k_tmp:       dw 0                    ; scratch for SP transfers
k_res_sp:    dw 0                    ; staged incoming SP
k_newid:     db 0                    ; factory: id being created
k_newtcb:    dw 0                    ; factory: its TCB pointer
k_swid:      db 0                    ; switch target id
k_dbtn:      db 0                    ; 31HY: DRIVE-button edge cell (roadmap
                                     ; 2a): 0 = released, 1 = held one
                                     ; tick, 2 = confirmed+ fired (caps:
                                     ; no repeat while held; release
                                     ; resets to 0)
k_cid:       db 0                    ; 2c (roadmap 2c): the task whose id
                                     ; flash is armed (valid while
k_cidcnt:    db 0                    ; flash, 0 = idle
k_cidsav:    BLOCK 9, 0              ; 2c (31JQ): the corner's saved 8
                                     ; pixel + 1 attr bytes, col 31
                                     ; (restored at the end of the flash)
k_fxpg:      db $FF                   ; page to install into the caller's
                                      ; slot 2 at k_sys_exit's tail
                                      ; ($FF = none); armed by k_do_switch
k_outpriv:   db 0                    ; outgoing task's private page
k_inpriv:    db 0                    ; incoming task's private page

; IPC mailbox (proposal-task-ipc.md §4.1): canonical copy only, kernel page
; Removed in the TRACE build: the IPC functions that use it are stubbed.
        IFNDEF NMT_TRACE
ipc_data:   BLOCK 16, 0              ; channel data bytes
ipc_mask:   BLOCK 32, 0              ; pending-reader masks, one WORD per
                                     ; channel (31KM 4l: bit n of the lo
                                     ; byte = task n of 0-7, bit n of the
                                     ; hi byte = task n+8 -- the half-half
                                     ; split and its k_chk_half guard are
                                     ; retired)
ipc_w:      BLOCK 6, 0               ; IPC staging: ch, kind, mask lo,
                                     ; mask hi, result (31KM 4l: the word
                                     ; masks pushed the result to +4)
        ENDIF

; load/save engine state (proposal-load-save.md phase 1)
        IFNDEF NMT_TRACE
k_catn:     db 0                    ; CAT: entry count
k_catp:     dw 0                    ; CAT: buffer pointer (caller's $5B00)
k_catmode:  db 0                    ; CAT: 0 = fn 14 fill (stride 14 w/
                                     ; sizes), 1 = fn 15 listing (drain
                                     ; k_catskip, stride 12)
k_catskip:  dw 0                    ; fn 15: survivors left to skip this walk
k_catcur:   dw 0                    ; fn 15: this chunk's start survivor index
        ENDIF                       ; (CAT vars TRACE strip)
k_ldtgt:    db 0                    ; target task id
k_ldtype:   db 0                    ; 0=BASIC 1=CODE 2=DATA-num 3=DATA-char
k_datnm:    db 0                    ; 1e phase C: DATA array name letter
k_ldstart:  dw 0                    ; CODE start / DATA array data pointer
k_ldlen:    dw 0                    ; payload length
k_name:     BLOCK 11, 0             ; 8.3 filename, space padded, upper
k_hdr:      BLOCK 19, 0             ; tape header block (flag+17+parity)
k_secbuf:   BLOCK 512, 0            ; SD sector.  NOTE: sd_read consumes
                                     ; the 2 trailing CRC bytes WITHOUT
                                     ; storing them -- the fc37b45 driver
                                     ; wrote 514 bytes and its overflow
                                     ; landed on k_spc/k_fattype below,
                                     ; corrupting every spc-dependent
                                     ; address calculation on each read
k_spc:      db 0                    ; sectors per cluster
k_fattype:  db 0                    ; 16 or 32
k_part:     BLOCK 4, 0              ; partition base LBA (0 = superfloppy)
k_sdhc:     db 0                    ; 1 = block addressing
k_sdcs:     db 0                    ; SPI CS value for the selected card
                                     ; ($FE = card 0 built-in, $FD = card 1);
                                     ; 0 = not yet defaulted, sd_init sets $FE
k_fdrive:   db 0                    ; 31HU: drive digit 0/1 from the name's
                                     ; mandatory d: prefix (k_find_fstr /
                                     ; PB_DRIVE) -- the syscall card select
k_nfats:    db 0
k_rootent:  dw 0
k_fatsz:    BLOCK 4, 0
k_fatstart: BLOCK 4, 0
k_rootdir:  BLOCK 4, 0
k_datastart:BLOCK 4, 0
k_rootclu:  BLOCK 4, 0
k_firstclu: BLOCK 4, 0
k_fsinfo:     BLOCK 4, 0             ; 31HC: FAT32 FSInfo sector LBA
                                     ; (0 on FAT16)
k_filesize: BLOCK 4, 0
k_cclu:     BLOCK 4, 0
k_csec:     BLOCK 4, 0
k_csinclu:  db 0
k_coff:     dw 0
k_wsec:     dw 0                   ; 31B5 witness: k_csec lo after .same inc
                                     ; ($5B2F/$5B30 = the 31B7 plate pair
                                     ; live on the caller's page; CAT's
                                     ; buffer overlaps them -- fixtures
                                     ; always POKE-zero both before a load)
k_byt:      db 0
k_addr:     dw 0
k_newvars:  dw 0
k_foff:     dw 0
k_t32:      BLOCK 4, 0
k_r32:      BLOCK 4, 0
k_xor:      db 0
k_swtsp:    dw 0                    ; 31HA x=21: the caller's SP, saved
                                     ; across the page-17 module run
k_swtcs:    db 0                    ; 31HA x=21: k_sdcs saved across the
                                     ; probe (it borrows card 1)
k_swtfn:    dw 0                    ; 31HC: the page-17 module entry the
                                     ; shared handler calls (swt_disp)
k_swtcut:   db 0                    ; 31HJ x=23: the crash-bisect cutoff
                                     ; (POKE 23297: phases 1..K-1 run)
k_swtmode:  db 0                    ; 31HL: 0 = the x=23 probe, 1 = a
                                     ; real SAVE (k_sys_save): swt3_main
                                     ; skips the probe-only phases

; fabricated startup context (§8/R18): laid out to be popped by k_resume
; -- order strictly mirrors k_resume's pop sequence. PC = $0000: the ROM
; cold start performs the full interpreter initialization itself.
tsk_ctx:
        db $00,$00                  ; A(I)/F -> I := 0 on first resume
        ; IY := sysvar base, not $0000: a newborn that derails into the
        ; ROM error route before its interpreter has initialized IY executes
        ; ERROR-2's LD (IY+$00),L ($0055); with birth IY=$0000 that writes
        ; the error byte through the ROM top page ($0000) instead of the
        ; child's private sysvars (2026-11-16 birth trace).  $5C3A is also
        ; what the ROM cold start sets IY to, so this costs nothing sane.
        db $5C,$3A                  ; IY
        db $00,$00                  ; IX
        db $00,$00                  ; H'L'
        db $00,$00                  ; D'E'
        db $00,$00                  ; B'C'
        db $00,$00                  ; A'F'
        db $00,$00                  ; HL
        db $00,$00                  ; DE
        db $00,$00                  ; BC
        db $00,$00                  ; AF
        dw TASK_ENTRY               ; PC -- popped by RETI
        ASSERT $ - tsk_ctx == TASK_CTX_LEN

k_bitmap:                            ; page bitmap, 1 = used (init: none)
        BLOCK MAX_PAGE/8, $FF

        ALIGN 2
KTCB:                                ; 16 TCBs, base + id*48 (§6.2)
        BLOCK 16*TCB_SIZE, 0         ; populated at runtime by the factory
        ASSERT $ - KTCB == 16*TCB_SIZE
        IFDEF NMT_TRACE
        DISPLAY "TRACE kernel page use: ", $, " (limit $4000)"
        ENDIF
        IFNDEF NMT_TRACE
        DISPLAY "M4 kernel page use: ", $, " (limit $4000)"
        ENDIF
        ; kernel page budget: the slot-1 window maps the WHOLE 8 KiB of
        ; page 16, so the full page is addressable.  (The old $1000 limit
        ; was a half-page convention; the 2026-11-17 kill/active syscalls
        ; pushed the REC build past it.)
        ASSERT $ - $2000 <= $2000    ; M4 stays within page 16

; ---------------------------------------------------------------------------
; 8c EXPAND-ONE WRAPPER, KERNEL HALF (pairs with expand_wrap at the SAME
; address in the ROM page -- see the full comment there).  Runs with
; slot 1 = THIS page (the spray victim): the engine's eight sub-$4000
; hop strips land at window $38E0-$3FFF (offsets $18E0-$1FFF), all
; free -- kernel data ends at window $3756 (offset $1756) and the $3FF0
; syscall stack is stale in task context (EXPAND-ONE never runs inside
; a syscall; DI blocks ticks for the duration).  NOTHING here clobbers
; registers: B=$18 flows from the stock $0D2B setup straight into the
; engine, and the Z80N native NEXTREG (ED 91) touches no registers at
; all.  The closing NEXTREG hands slot 1 back to page 13 and fetch
; resumes at $392C in the ROM page (expand_wrap_r: ei/ret).
; ---------------------------------------------------------------------------
        ORG KERNEL_WRAP_OFF
expand_wrap_k:
        call $0E00                  ; the stock scroll engine; its spray
                                    ; hits this page's free tail
        nextreg $51, PAGE_ROM_HI    ; slot 1 -> page 13; fetch continues
                                    ; at $392C, back in the ROM page
                                    ; (expand_wrap_r)
        ASSERT $ <= $392C           ; ends at $392B, inside the gap
                                    ; between the $38E0 and $39E0
                                    ; spray strips

; ===========================================================================
; Part 3.5 -- page 17: the SD-write/save module (31HA phase 2)
; ===========================================================================
; Bank 8's upper page, EMPTY until now: the save feature's code home.
; The kernel maps it at slot 7 ($E000) for the duration of a module
; run (k_sys_info's x=21 handler now; k_sys_save in phase 5), with SP
; already switched to the kernel-page gap -- the caller's stack is
; unreachable while its slot-7 page is remapped.  The kernel page (slot
; 1) stays mapped throughout, so every $2xxx-$3FFF helper (sd_*/fat_*
; and the kernel vars) is called and read directly from here.
        IFNDEF NMT_TRACE
        MMU 7, 17, $E000
        ORG $E000

; sd_write: BCDE = 32-bit LBA (B = MSB) -> CMD24 single-sector write of
; k_secbuf to the card selected by k_sdcs.  CF=1 on failure.  Mirrors
; sd_read's transaction shape (CS discipline, 8 idle clocks, SDSC byte
; addressing via LBA<<9, the fc37b45 trailing-clock order); the SPI CRC
; stays disabled -- the card clocks the two dummy CRC bytes after the
; data but does not check them.
sd_write:
        ld a,$FF
        out ($E7),a                 ; CS high
        ld b,8                      ; 8 idle clocks before the command
.idle:  ld a,$FF
        call sd_xchg
        djnz .idle
        ld a,(k_sdcs)
        out ($E7),a                 ; CS low: start of transaction
        ld a,(k_sdhc)
        or a
        jr nz,.hc
        ld a,9                      ; SDSC: byte address = LBA << 9
.shl:   push af
        or a
        rl e
        rl d
        rl c
        rl b
        pop af
        dec a
        jr nz,.shl
.hc:    ld h,$FF                    ; the SPI default CRC byte
        ld a,$18                    ; CMD24 (sd_cmd ors $40 -> $58)
        call sd_cmd
        or a
        jr nz,.err
        ld a,$FF                    ; one gap byte before the token
        call sd_xchg
        ld a,$FE                    ; data token: single block write
        call sd_xchg
        ld hl,k_secbuf              ; 512 data bytes from k_secbuf
        ld bc,512
.wr:    ld a,(hl)
        call sd_xchg
        inc hl
        dec bc
        ld a,b
        or c
        jr nz,.wr
        ld a,$FF                    ; two dummy CRC bytes (CRC off)
        call sd_xchg
        ld a,$FF
        call sd_xchg
        ld hl,40000                 ; data-response token timeout
.dr:    push hl
        ld a,$FF
        call sd_xchg
        pop hl
        and $1F                     ; xxx0sss1: status 00101 = accepted
        cp $05
        jr z,.busy
        dec hl
        ld a,h
        or l
        jr nz,.dr
        jr .err
.busy:  ld b,8                      ; busy: DO stays low until the
.bout:  ld hl,0                     ; program cycle ends; bounded at
.bin:   ld a,$FF                    ; ~8 x 65k polls (~350 ms at 28 MHz
        call sd_xchg                ; -- the SD spec allows 250 ms)
        cp $FF
        jr z,.done
        dec hl
        ld a,h
        or l
        jr nz,.bin
        djnz .bout
.err:   ld a,$FF                    ; a clock to flush the data phase,
        call sd_xchg                ; then CS high (sd_read's .err shape)
        ld a,$FF
        out ($E7),a
        scf
        ret
.done:  ld a,$FF                    ; trailing clock with CS still low,
        call sd_xchg                ; then CS high: the fc37b45 order
        ld a,$FF
        out ($E7),a
        or a                        ; CF = 0
        ret

; swt_wsec: write k_secbuf at k_csec via sd_write (BCDE load helper).
; 31IR: the 31IH double-write guard is RETIRED -- its card-1
; transformed-transaction hypothesis died in the hunt (reads/writes
; were proven reliable; the real bug was the CAT-space residue at the
; x=23 mode cell).  One write, CF propagates from sd_write.
swt_wsec:
        ld hl,k_csec
        ld e,(hl)
        inc hl
        ld d,(hl)
        inc hl
        ld c,(hl)
        inc hl
        ld b,(hl)
        jp sd_write

; swt_sum: HL = 16-bit sum of k_secbuf's 512 bytes (wraps; both probe
; rounds fold identically, so the compare still separates mismatches)
swt_sum:
        ld hl,0
        ld de,k_secbuf
        ld bc,512
.ss:    ld a,(de)
        add a,l
        ld l,a
        jr nc,.sn
        inc h
.sn:    inc de
        dec bc
        ld a,b
        or c
        jr nz,.ss
        ret

; swt_main: the x=21 self-test.  k_sdcs must already point at the card
; under test (the kernel stub borrows card 1 and restores the selector).
; A = 0 / CF = 0 on pass; A = ERR_IO / CF = 1 on any failure.
; Method: the FAT itself names a disposable sector -- the FIRST FREE
; cluster belongs to no file, so its content is don't-care and even a
; power cut mid-test cannot damage card data (the FAT is never written
; here; phase 3 owns FAT mutations).  Two round trips on that cluster's
; first sector: (1) read -> write the identical bytes -> re-read ->
; compare 16-bit sums: proves a CMD24 transaction does not break the
; card's read path or leave it streaming; (2) write a generated
; $5A/$A5-by-address-parity pattern -> re-read -> byte-exact compare:
; proves the write landed at the right LBA with the right bytes.
swt_main:
        ld a,$51                    ; 31IN stage witness: a fail now
        ld (swt_step),a             ; names its step in the USR code:
        call sd_init                ; $FF51 sd_init, $52 fat_init, $53
        jp c,.io                    ; FAT scan, $54 rd, $55 wr, $56
        ld a,$52                    ; re-read, $57 sum mismatch, $58
        ld (swt_step),a             ; pattern wr, $59 re-read, $5A the
        call fat_init               ; byte compare (was a flat $FF05)
        jp c,.io
        ; -- scan the FAT sectors for the first free cluster (>= 2) --
        ld a,$53
        ld (swt_step),a
        ld hl,(k_fatstart)          ; k_csec := FAT LBA
        ld (k_csec),hl
        ld hl,(k_fatstart+2)
        ld (k_csec+2),hl
        ld c,0                      ; C = FAT sector index (<= 15)
.fats:  push bc
        call sd_read_ksec
        pop bc
        jp c,.io
        ld a,(k_fattype)
        cp 32
        jp z,.f32
        ; -- FAT16: 256 16-bit entries per FAT sector; entry 0 = free --
        ld hl,k_secbuf
        ld e,0                      ; E = entry index within the sector
        ld a,c
        or a
        jr nz,.s16
        ld hl,k_secbuf+4            ; sector 0: skip entries 0/1 (the
        ld e,2                      ; media descriptor and the EOC mark)
.s16:   ld b,0                      ; 256 entries
.e16:   ld a,(hl)
        inc hl
        or (hl)
        inc hl
        jp z,.f16f                  ; both bytes 0: a free cluster
        inc e
        djnz .e16
        jp .nextf
.f16f:  ld h,c                      ; HL = C*256 + E: the free cluster
        ld l,e
        jr .found
.f32:   ld hl,k_secbuf              ; -- FAT32: 128 32-bit entries --
        ld e,0
        ld a,c
        or a
        jr nz,.s32
        ld hl,k_secbuf+8            ; sector 0: skip entries 0/1
        ld e,2
.s32:   ld b,0                      ; 128 entries
.e32:   ld a,(hl)
        inc hl
        or (hl)
        inc hl
        or (hl)
        inc hl
        or (hl)
        inc hl
        jr z,.f32f
        inc e
        djnz .e32
        jp .nextf
.f32f:  ld h,0                      ; HL = C*128 + E
        ld l,c
        add hl,hl
        add hl,hl
        add hl,hl
        add hl,hl
        add hl,hl
        add hl,hl
        add hl,hl
        ld a,l
        add a,e
        ld l,a
        ld a,h
        adc a,0
        ld h,a
.found: ld (k_cclu),hl              ; k_csec := the cluster's sector 0
        ld hl,0
        ld (k_cclu+2),hl
        call k_csec_calc
        ; -- round 1: read -> identical write -> re-read -> sums --
        ld a,$54                    ; 31IN: the round-1 stages
        ld (swt_step),a
        call sd_read_ksec
        jp c,.io                    ; 31HX: jr -- the pass-tail k_ret cells
        call swt_sum                ; pushed .io out of jr range
        ld (swt_sav),hl
        ld a,$55
        ld (swt_step),a
        call swt_wsec
        jp c,.io
        ld a,$56
        ld (swt_step),a
        call sd_read_ksec
        jp c,.io
        call swt_sum
        ld de,(swt_sav)
        or a
        sbc hl,de
        ld a,$57
        ld (swt_step),a
        jr nz,.io
        ; -- round 2: pattern write -> re-read -> byte-exact --
        ld hl,k_secbuf
        ld bc,512
.fill:  ld a,$5A                    ; even address bytes $5A, odd $A5
        bit 0,l
        jr z,.fl
        ld a,$A5
.fl:    ld (hl),a
        inc hl
        dec bc
        ld a,b
        or c
        jr nz,.fill
        ld a,$58
        ld (swt_step),a
        call swt_wsec
        jr c,.io
        ld a,$59
        ld (swt_step),a
        call sd_read_ksec
        jr c,.io
        ld hl,k_secbuf
        ld bc,512
        ld a,$5A
        ld (swt_step),a
.cmp:   ld a,$5A
        bit 0,l
        jr z,.cx
        ld a,$A5
.cx:    xor (hl)
        jr nz,.io
        inc hl
        dec bc
        ld a,b
        or c
        jr nz,.cmp
        xor a                       ; pass: A = 0, CF = 0
        ld (k_ret),a                ; 31HW: the module owns k_ret now
        ld (k_ret+1),a               ; (k_modrun no longer zeroes it)
        ret
.nextf: inc c                       ; no free entry in this FAT sector
        ld a,c
        cp 16
        jr nc,.io                   ; no free cluster found: fail
        ld a,(k_csec)               ; k_csec += 1 (32-bit)
        inc a
        ld (k_csec),a
        jr nz,.nfa
        ld a,(k_csec+1)
        inc a
        ld (k_csec+1),a
        jr nz,.nfa
        ld a,(k_csec+2)
        inc a
        ld (k_csec+2),a
        jr nz,.nfa
        ld a,(k_csec+3)
        inc a
        ld (k_csec+3),a
.nfa:   jp .fats
.io:    ld a,(swt_step)             ; 31IN: the stage witness -- the USR
        or a                        ; result is $FF51..$FF5A naming the
        jr nz,.io2                  ; failing step (0: flat ERR_IO)
        ld a,ERR_IO
.io2:   scf
        ret

; ---- phase 3 (31HC): the FAT write-side -------------------------------
; All cluster values are 32-bit little-endian cells, matching the
; kernel's k_cclu convention.  EOC: FAT16 $FFF8+, FAT32 $0FFFFFF8+.

; swt_disp: call the page-17 entry named by the kernel cell k_swtfn
; (the shared x=21/x=22 handler sets it before the remap).
swt_disp:
        ld hl,(k_swtfn)
        jp (hl)

; fat_entry_loc: address the FAT entry of cluster k_cclu WITHOUT
; reading it: k_csec = k_fatstart + secadd (FAT copy 1), k_foff = the
; NINE-bit byte offset in the sector.  Mirrors k_next_cluster's math
; verbatim -- the 31CW/31DD carry lessons; do not "simplify" the
; shift-out into the foff high byte.
fat_entry_loc:
        ld a,(k_fattype)
        cp 16
        jr z,.f16
        ld a,(k_cclu)             ; FAT32: foff = (clu & 127) * 4
        and 127
        add a,a
        add a,a
        ld (k_foff),a
        ld a,0
        adc a,0
        ld (k_foff+1),a
        ld hl,(k_cclu)
        ld (k_t32),hl
        ld hl,(k_cclu+2)
        ld (k_t32+2),hl
        ld b,7                     ; secadd = clu >> 7
.s32:   or a
        ld a,(k_t32+3)
        rra
        ld (k_t32+3),a
        ld a,(k_t32+2)
        rra
        ld (k_t32+2),a
        ld a,(k_t32+1)
        rra
        ld (k_t32+1),a
        ld a,(k_t32)
        rra
        ld (k_t32),a
        djnz .s32
        jr .common
.f16:   ld a,(k_cclu)              ; FAT16: foff = clu_lo * 2 (9 bits)
        add a,a
        ld (k_foff),a
        ld a,0
        adc a,0
        ld (k_foff+1),a
        ld a,(k_cclu+1)            ; secadd = clu >> 8
        ld (k_t32),a
        xor a
        ld (k_t32+1),a
        ld (k_t32+2),a
        ld (k_t32+3),a
.common:
        ld hl,(k_fatstart)
        ld de,(k_t32)
        add hl,de
        ld (k_csec),hl
        ld hl,(k_fatstart+2)
        ld de,(k_t32+2)
        adc hl,de
        ld (k_csec+2),hl
        ret

; fat_get_entry: read the FAT entry of cluster k_cclu into swt_val.
; CF=1 on IO error.  Clobbers k_secbuf/k_csec/k_foff.
fat_get_entry:
        call fat_entry_loc
        call sd_read_ksec
        ret c
        ; 31JG: same agree-and-retry as k_next_cluster -- the verify
        ; link checks (steps 12/13), the gone check and swt_erase all
        ; read the FAT in the same post-write context where the hop
        ; read proved flaky (111624). k_t32 is dead: fat_entry_loc
        ; already folded it into k_csec.
.agy:   ld de,(k_foff)
        ld hl,k_secbuf
        add hl,de
        ld a,(hl)
        ld (k_t32),a
        inc hl
        ld a,(hl)
        ld (k_t32+1),a
        inc hl
        ld a,(hl)
        ld (k_t32+2),a
        inc hl
        ld a,(hl)
        ld (k_t32+3),a
        call sd_read_ksec
        ret c
        ld de,(k_foff)
        ld hl,k_secbuf
        add hl,de
        ld a,(hl)
        cp (k_t32)
        jr nz,.ag3
        inc hl
        ld a,(hl)
        cp (k_t32+1)
        jr nz,.ag3
        inc hl
        ld a,(hl)
        cp (k_t32+2)
        jr nz,.ag3
        inc hl
        ld a,(hl)
        cp (k_t32+3)
        jr nz,.ag3
        jr .extr
.ag3:   call sd_read_ksec
        ret c
.extr:  ld hl,k_secbuf
        ld de,(k_foff)
        add hl,de
        ld e,(hl)
        inc hl
        ld d,(hl)
        ld (swt_val),de
        xor a
        ld (swt_val+2),a
        ld (swt_val+3),a
        ld a,(k_fattype)
        cp 16
        ret z
        inc hl
        ld e,(hl)
        inc hl
        ld d,(hl)
        ld (swt_val+2),de
        ret

; fat_set_entry: set the FAT entry of cluster k_cclu to the dword at
; swt_val.  RMW through k_secbuf; writes BOTH FAT copies (the mirror
; copy sits at k_fatstart + k_fatsz).  CF=1 on IO error.
fat_set_entry:
        call fat_entry_loc
        call sd_read_ksec
        ret c
        ld hl,k_secbuf
        ld de,(k_foff)
        add hl,de
        ld de,(swt_val)
        ld (hl),e
        inc hl
        ld (hl),d
        ld a,(k_fattype)
        cp 16
        jr z,.w16
        inc hl
        ld de,(swt_val+2)
        ld (hl),e
        inc hl
        ld (hl),d
.w16:   call swt_wsec              ; FAT copy 1 (k_csec)
        ret c
        ld hl,(k_csec)             ; copy 2 = copy 1 + fatsz (32-bit)
        ld de,(k_fatsz)
        add hl,de
        ld (k_csec),hl
        ld hl,(k_csec+2)
        ld de,(k_fatsz+2)
        adc hl,de
        ld (k_csec+2),hl
        jp swt_wsec

; fsinfo_get: HL = the FSInfo free-cluster count's low word (FAT32; 0
; on FAT16 -- the net-zero comparisons only need the low word).
; CF=1 on IO error.
fsinfo_get:
        ld a,(k_fattype)
        cp 32
        jr z,.f32
        ld hl,0
        xor a                 ; 31HE fix: cp set CF (16 < 32) -- the
        ret                    ; no-op path must return CF = 0
.f32:   ld hl,(k_fsinfo)
        ld (k_csec),hl
        ld hl,(k_fsinfo+2)
        ld (k_csec+2),hl
        call sd_read_ksec
        ret c
        ld hl,(k_secbuf+488)
        ret

; fsinfo_adj: adjust the FSInfo free-cluster count (FAT32 only).
; A = 0: subtract BC; A = 1: add BC.  No-op (CF=0) on FAT16.
; CF=1 on IO error.
fsinfo_adj:
        ld (swt_dir),a
        ld a,(k_fattype)
        cp 32
        jr nz,.f16no           ; 31HE fix: cp set CF (16 < 32) -- the
        ld hl,(k_fsinfo)        ; no-op path must return CF = 0
        ld (k_csec),hl
        ld hl,(k_fsinfo+2)
        ld (k_csec+2),hl
        call sd_read_ksec
        ret c
        ld hl,k_secbuf+488
        ld a,(swt_dir)
        or a
        jr z,.sub
        ld a,(hl)                  ; count += BC (32-bit)
        add a,c
        ld (hl),a
        inc hl
        ld a,(hl)
        adc a,b
        ld (hl),a
        inc hl
        ld a,(hl)
        adc a,0
        ld (hl),a
        inc hl
        ld a,(hl)
        adc a,0
        ld (hl),a
        jp .wr
.sub:   ld a,(hl)                  ; count -= BC (32-bit)
        sub c
        ld (hl),a
        inc hl
        ld a,(hl)
        sbc a,b
        ld (hl),a
        inc hl
        ld a,(hl)
        sbc a,0
        ld (hl),a
        inc hl
        ld a,(hl)
        sbc a,0
        ld (hl),a
.wr:    jp swt_wsec
.f16no: xor a                     ; CF = 0: the FAT16 no-op succeeded
        ret

; fat_alloc: BC = cluster count wanted (1..128).  TWO PHASES: phase A
; scans the FAT from entry 2 collecting free clusters into swt_lst
; (dword entries; the list drives everything, so no scan state has to
; survive an IO); phase B links them (lst[i] := lst[i+1], last := EOC)
; and decrements the FSInfo free count.  Returns CF=1 on failure (IO
; or not enough free clusters); on success swt_first = the chain head.
fat_alloc:
        ld a,b
        or c
        ret z                      ; 0 wanted: nothing to do
        ld (swt_want),bc
        ld hl,0
        ld (swt_cnt),hl
        ld ix,swt_lst
        ld hl,(k_fatstart)         ; scan starts at FAT sector 0
        ld (k_csec),hl
        ld hl,(k_fatstart+2)
        ld (k_csec+2),hl
        ld hl,0                     ; running cluster number: starts at 0
        ld (swt_clu),hl            ; so it EQUALS the entry's index (31HD
        ld hl,0                     ; fix: it started at 2 with the pointer
        ld (swt_clu+2),hl           ; at entry 0, recording every free
        ld (swt_sec),hl             ; cluster as +2 -- wrong chains; entries
                                    ; 0/1 are nonzero markers, so the
                                    ; zero-test skips them by itself)
.asec:  ld hl,(k_fatsz)             ; bound: sector index < fatsz (a
        ld de,(swt_sec)             ; > 65535-sector FAT is out of scope)
        or a
        sbc hl,de
        jp c,.io
        call sd_read_ksec
        jp c,.io
        ld hl,k_secbuf
        ld a,(k_fattype)
        cp 16
        jr z,.a16
        ld b,128                    ; FAT32: 128 entries/sector
        ld c,4
        jr .aent
.a16:   ld b,0                      ; FAT16: 256 entries/sector
        ld c,2
.aent:  ld a,(hl)                   ; free entry = all bytes zero
        or a
        jr nz,.askip
        push hl
        inc hl
        ld a,(hl)
        or a
        jr nz,.ap1
        ld a,c
        cp 4
        jr nz,.afree                ; FAT16: 2 bytes tested = free
        inc hl
        ld a,(hl)
        or a
        jr nz,.ap1
        inc hl
        ld a,(hl)
        or a
        jr nz,.ap1
.afree: pop hl
        push hl                     ; 31KY: keep the entry pointer -- the
        ld a,(swt_clu)             ; cnt bookkeeping below clobbered hl
        ld (ix+0),a                 ; (ld hl,(swt_cnt)), so after the first
        ld a,(swt_clu+1)            ; free entry the scan resumed from a
        ld (ix+1),a                 ; wild pointer and recorded at most one
        ld a,(swt_clu+2)            ; free cluster per FAT sector
        ld (ix+2),a
        ld a,(swt_clu+3)
        ld (ix+3),a
        inc ix
        inc ix
        inc ix
        inc ix
        ld hl,(swt_cnt)
        inc hl
        ld (swt_cnt),hl
        ld de,(swt_want)
        or a
        sbc hl,de
        pop hl                      ; entry pointer back (pop keeps flags)
        jr nz,.askip                ; still advance the running cluster
        jp .blink                   ; enough: link them up
.ap1:   pop hl
.askip: ; advance the running cluster number (32-bit inc)
        ld a,(swt_clu)
        inc a
        ld (swt_clu),a
        jr nz,.askip2
        ld a,(swt_clu+1)
        inc a
        ld (swt_clu+1),a
        jr nz,.askip2
        ld a,(swt_clu+2)
        inc a
        ld (swt_clu+2),a
        jr nz,.askip2
        ld a,(swt_clu+3)
        inc a
        ld (swt_clu+3),a
.askip2:
        ld de,0                     ; entry += stride
        ld e,c
        add hl,de
        djnz .aent
        ld hl,(k_csec)              ; next FAT sector (32-bit inc)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        jr nz,.anc
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.anc:   ld hl,(swt_sec)
        inc hl
        ld (swt_sec),hl
        jp .asec
.blink: ld hl,(swt_lst)             ; phase B: swt_first := lst[0]
        ld (swt_first),hl
        ld hl,(swt_lst+2)
        ld (swt_first+2),hl
        ld hl,(swt_cnt)             ; links = count - 1
        ld de,1
        or a
        sbc hl,de
        ld ix,swt_lst               ; 31HS: the single-cluster path (jp
        jp z,.blast                 ; z below) lands at .blast with phase
                                    ; A's IX = swt_lst+4*want -- .blast
                                    ; then wrote the EOC marker into the
                                    ; STALE lst[1] slot (zeros/garbage from
                                    ; a previous fat_alloc), leaving the
                                    ; allocated cluster's FAT entry ZERO =
                                    ; free: the next save's fat_alloc
                                    ; handed out the SAME cluster again
                                    ; and overwrote the file (pmark's
                                    ; hello/hallo pair: two dirents, one
                                    ; cluster; also the 31HE-era stray
                                    ; "leaked" clusters = EOC markers on
                                    ; random stale numbers). The reset is
                                    ; redundant for the multi-cluster path
                                    ; (.bloop re-sets IX and leaves it at
                                    ; lst[count-1]).
        ld (swt_left),hl
        ld ix,swt_lst
.bloop: ld a,(ix+0)                 ; k_cclu := lst[i]
        ld (k_cclu),a
        ld a,(ix+1)
        ld (k_cclu+1),a
        ld a,(ix+2)
        ld (k_cclu+2),a
        ld a,(ix+3)
        ld (k_cclu+3),a
        ld a,(ix+4)                 ; swt_val := lst[i+1]
        ld (swt_val),a
        ld a,(ix+5)
        ld (swt_val+1),a
        ld a,(ix+6)
        ld (swt_val+2),a
        ld a,(ix+7)
        ld (swt_val+3),a
        call fat_set_entry
        jp c,.io
        ld de,4
        add ix,de
        ld hl,(swt_left)
        dec hl
        ld (swt_left),hl
        ld a,h
        or l
        jr nz,.bloop
.blast: ld a,(ix+0)                 ; last entry := EOC
        ld (k_cclu),a
        ld a,(ix+1)
        ld (k_cclu+1),a
        ld a,(ix+2)
        ld (k_cclu+2),a
        ld a,(ix+3)
        ld (k_cclu+3),a
        ld hl,$FFFF
        ld (swt_val),hl
        ld hl,0
        ld (swt_val+2),hl
        ld a,(k_fattype)
        cp 16
        jr z,.b16e
        ld hl,$0FFF                 ; FAT32 EOC = $0FFFFFFF
        ld (swt_val+2),hl
.b16e:  call fat_set_entry
        jp c,.io
        ld bc,(swt_cnt)             ; FSInfo -= count
        xor a                       ; (direction 0 = subtract)
        call fsinfo_adj
        ret
.io:    ld a,ERR_IO
        scf
        ret

; fat_free_chain: free the chain starting at the cluster dword at
; swt_dclu: each entry is set to 0; the freed count lands in swt_free.
; Walks via fat_get_entry; stops at EOC/0 and after 4096 steps (a
; corrupt chain cannot loop forever).  CF=1 on IO error.
fat_free_chain:
        ld hl,0
        ld (swt_free),hl
        ld hl,(swt_dclu)
        ld (k_cclu),hl
        ld hl,(swt_dclu+2)
        ld (k_cclu+2),hl
        ld hl,4096
        ld (swt_guard),hl
.loop:  ld a,(k_cclu)               ; current == 0: broken chain, stop
        or a
        jr nz,.nz1
        ld a,(k_cclu+1)
        or a
        jr z,.done
.nz1:   ld a,(k_fattype)            ; current is EOC: stop
        cp 16
        jr nz,.st32
        ld a,(k_cclu+1)
        cp $FF
        jr c,.go
        ld a,(k_cclu)
        cp $F8
        jr nc,.done
        jr .go
.st32:  ld a,(k_cclu+3)
        or a
        jr nz,.done
        ld a,(k_cclu+2)
        and $F0
        jr nz,.done
.go:    call fat_get_entry          ; next := entry(current)
        jp c,.io
        ld hl,(swt_val)
        ld (swt_nxt),hl
        ld hl,(swt_val+2)
        ld (swt_nxt+2),hl
        ld hl,0                      ; entry(current) := 0
        ld (swt_val),hl
        ld (swt_val+2),hl
        call fat_set_entry
        jp c,.io
        ld hl,(swt_free)
        inc hl
        ld (swt_free),hl
        ld hl,(swt_nxt)             ; current := next
        ld (k_cclu),hl
        ld hl,(swt_nxt+2)
        ld (k_cclu+2),hl
        ld hl,(swt_guard)
        dec hl
        ld (swt_guard),hl
        ld a,h
        or l
        jr nz,.loop
        jr .io                       ; guard exhausted: corrupt chain
.done:  xor a                        ; CF = 0
        ret
.io:    ld a,ERR_IO
        scf
        ret

; dir_scan: A = mode: 0 = find the first free slot (entry's first byte
; $00 = never used, or $E5 = deleted), 1 = find the 11-byte 8.3 name at
; k_name (skipping deleted and LFN/volume entries, stopping at $00).
; Walks the root directory: FAT16 fixed root, FAT32 root-cluster
; chain.  Returns A = 0 not found / 1 found; CF = 1 IO error.  On
; found: swt_dsec = the entry's sector LBA, swt_doff = the entry's byte
; offset in the sector, swt_dclu = the entry's first cluster (stale for
; a free slot), swt_dsiz = its size; k_secbuf holds that sector.
dir_scan:
        ld (swt_mode),a
        ld a,(k_fattype)
        cp 16
        jr z,.f16i
        ld hl,(k_rootclu)            ; FAT32: the root cluster chain
        ld (k_cclu),hl
        ld hl,(k_rootclu+2)
        ld (k_cclu+2),hl
        call k_csec_calc
        ld a,(k_spc)
        ld l,a
        ld h,0
        ld (swt_secs),hl
        jr .sec
.f16i:  ld hl,(k_rootdir)            ; FAT16: rootent/16 fixed sectors
        ld (k_csec),hl
        ld hl,(k_rootdir+2)
        ld (k_csec+2),hl
        ld a,(k_rootent)
        ld l,a
        ld a,(k_rootent+1)
        ld h,a
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        ld (swt_secs),hl
.sec:   call sd_read_ksec
        jp c,.io
        ; (31JE's agreeing read removed with the hunt witnesses -- it
        ; chased the .cmp C-clobber and never caught anything real)
        ld ix,k_secbuf
        ld c,16                      ; 16 entries per sector
.ent:   ld a,(swt_mode)
        or a
        jr nz,.look
        ld a,(ix+0)                  ; free-slot mode
        or a
        jr z,.found
        cp $E5
        jr z,.found
        jr .nent
.look:  ld a,(ix+0)                  ; lookup mode
        cp $E5
        jr z,.nent
        or a
        jp z,.nf                      ; $00: end of directory
        ld a,(ix+11)
        cp $0F                        ; LFN / volume entries
        jr z,.nent
        push ix                       ; folded 11-byte compare
        pop hl
        push bc                       ; 31JH: C is the 16-entry sector
        ld de,k_name                  ; counter; the old compare used
        ld b,11                       ; `ld c,a` as the lowercase temp,
.cmp:   ld a,(de)                     ; re-arming C to the last compared
        or $20                        ; byte on every name mismatch.  The
        ld c,a                        ; sector then NEVER advanced and ix
        ld a,(hl)                     ; marched past k_secbuf into the
        or $20                        ; kernel plate cells: the walk
        cp c                          ; "found" k_name itself in RAM (a
        jr nz,.cmx                    ; phantom match -- why it ever
        inc de                        ; passed) or died at a $00 in the
        inc hl                        ; garbage (the $FF19/$FF3B fails).
        djnz .cmp                     ; The card bytes program the
.cmx:   pop bc                        ; mismatch sequence, so the dir
        jr nz,.nent                   ; contents decided pass/fail --
        jr .found                     ; pop keeps the flags; LOAD's
.nent:  ld de,32                      ; k_scan_dir_sec never had this
        add ix,de                     ; (B counts the name, C the
        dec c                         ; entries -- the correct split)
        jr nz,.ent
        ld hl,(k_csec)               ; next sector (32-bit inc)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        jr nz,.nc
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.nc:    ld hl,(swt_secs)
        dec hl
        ld (swt_secs),hl
        ld a,h
        or l
        jp nz,.sec                   ; 31JE: was jr -- the agreeing-read
                                    ; block grew the distance past JR
                                    ; range
        ld a,(k_fattype)             ; sector run done: FAT32 next root
        cp 16                        ; cluster, FAT16 end of root
        jp z,.nf
        call k_next_cluster
        jp c,.nf
        call k_csec_calc
        ld a,(k_spc)
        ld l,a
        ld h,0
        ld (swt_secs),hl
        jp .sec
.found: ld hl,(k_csec)               ; outputs
        ld (swt_dsec),hl
        ld hl,(k_csec+2)
        ld (swt_dsec+2),hl
        push ix
        pop hl
        ld de,k_secbuf
        or a
        sbc hl,de
        ld (swt_doff),hl
        ld l,(ix+26)                 ; first cluster lo
        ld h,(ix+27)
        ld (swt_dclu),hl
        ld a,(k_fattype)
        cp 32
        jr z,.hi
        ld hl,0
        ld (swt_dclu+2),hl
        jr .sz
.hi:    ld l,(ix+20)                 ; FAT32 first cluster hi
        ld h,(ix+21)
        ld (swt_dclu+2),hl
.sz:    ld l,(ix+28)                 ; size (32-bit)
        ld h,(ix+29)
        ld (swt_dsiz),hl
        ld l,(ix+30)
        ld h,(ix+31)
        ld (swt_dsiz+2),hl
        ld a,1
        or a                         ; CF = 0
        ret
.nf:    xor a
        ret
.io:    ld a,ERR_IO
        scf
        ret

; dir_make: build the 32-byte dir entry at k_secbuf+swt_doff (the
; sector as left by dir_scan mode 0): name from k_name, attr $20
; (archive), first cluster from swt_first, size from swt_dsiz, a fixed
; 2025-06-14 / 12:00 stamp ($5ACE / $6000); then write the sector
; back.  CF=1 on IO error.
dir_make:
        ld hl,k_secbuf
        ld de,(swt_doff)
        add hl,de           ; HL = the entry slot
        ex de,hl            ; 31HF fix: LDIR copies (HL) -> (DE); the
        ld hl,k_name        ; 31HC code had source/dest REVERSED -- it
        ld bc,11            ; copied the slot's $00s INTO k_name and
        ldir                ; left the slot's name bytes $00: the entry
        ex de,hl            ; went to the card as an invisible $00
                             ; tombstone (verify + CAT both stopped at
                             ; it -> the $FF19 phase-9 fail)
        ld (hl),$20                  ; 11: attr = archive
        inc hl
        xor a
        ld (hl),a                    ; 12: NTRes
        inc hl
        ld (hl),a                    ; 13: CrtTimeTenth
        inc hl
        ld (hl),a                    ; 14-15: CrtTime = $6000
        inc hl
        ld (hl),$60
        inc hl
        ld (hl),$CE                  ; 16-17: CrtDate = $5ACE
        inc hl
        ld (hl),$5A
        inc hl
        ld (hl),$CE                  ; 18-19: LstAccDate
        inc hl
        ld (hl),$5A
        inc hl
        ld a,(k_fattype)             ; 20-21: FstClusHI (FAT32 only)
        cp 32
        jr z,.hi2
        xor a
        ld (hl),a
        inc hl
        ld (hl),a
        jr .wrt
.hi2:   ld a,(swt_first+2)
        ld (hl),a
        inc hl
        ld a,(swt_first+3)
        ld (hl),a
.wrt:   inc hl
        ld (hl),$00                  ; 22-23: WrtTime = $6000
        inc hl
        ld (hl),$60
        inc hl
        ld (hl),$CE                  ; 24-25: WrtDate = $5ACE
        inc hl
        ld (hl),$5A
        inc hl
        ld a,(swt_first)             ; 26-27: FstClusLO
        ld (hl),a
        inc hl
        ld a,(swt_first+1)
        ld (hl),a
        inc hl
        ld a,(swt_dsiz)              ; 28-31: size
        ld (hl),a
        inc hl
        ld a,(swt_dsiz+1)
        ld (hl),a
        inc hl
        ld a,(swt_dsiz+2)
        ld (hl),a
        inc hl
        ld a,(swt_dsiz+3)
        ld (hl),a
        jp swt_wsec

; swt_erase: erase the entry located by a prior dir_scan: free its
; cluster chain (swt_dclu, FSInfo += freed) and mark the entry $E5.
; CF=1 on IO error.
swt_erase:
        call fat_free_chain
        ret c
        ld bc,(swt_free)
        ld a,1                       ; direction 1 = add back
        call fsinfo_adj
        ret c
        ld hl,(swt_dsec)
        ld (k_csec),hl
        ld hl,(swt_dsec+2)
        ld (k_csec+2),hl
        call sd_read_ksec
        ret c
        ld hl,k_secbuf
        ld de,(swt_doff)
        add hl,de
        ld (hl),$E5
        jp swt_wsec

; swt2_main: the x=22 self-test -- a full FAT create/delete cycle on a
; throwaway "SWTEST  TAP" entry, NET-ZERO on the card.  Sequence:
; heal (erase a leftover entry from a crashed prior run), snapshot the
; FSInfo free count (FAT32), allocate a 2-cluster chain, create the
; dir entry, verify (entry fields + chain links + EOC), erase (free
; the chain, $E5 the entry), verify it reads back gone and the FSInfo
; count is unchanged.  A = 0 / CF = 0 pass; CF = 1 fail with
; A = $10 + swt_step, so the USR result names the failing phase:
; $11 sd_init, $12 fat_init, $13 heal scan, $14 heal erase,
; $15 fsinfo snapshot, $16 fat_alloc, $17 free-slot scan ($18 root
; full), $19 verify scan ($1A not found), $1B first-cluster compare,
; $1C size compare, $1D link1, $1E link2, $1F erase, $20 gone scan,
; $21 head-entry-0, $22 fsinfo net-zero.
; NOTE: a crash between the alloc and the entry-create can orphan the
; chain (leaked clusters the heal pass cannot see); acceptable for a
; self-test on the scratch card -- only a reformat would reclaim them.
swt2_main:
        ld a,1
        ld (swt_step),a
        call sd_init
        jp c,.io
        ld a,2
        ld (swt_step),a
        call fat_init
        jp c,.io
        ld hl,swt_nm11               ; k_name := "SWTEST  TAP"
        ld de,k_name
        ld bc,11
        ldir
        ld a,3                       ; heal: erase a leftover entry
        ld (swt_step),a
        ld a,1
        call dir_scan
        jp c,.io
        or a
        jr z,.clean
        ld a,4
        ld (swt_step),a
        call swt_erase
        jp c,.io
.clean: ld a,5                       ; snapshot the free count
        ld (swt_step),a
        call fsinfo_get
        jp c,.io
        ld (swt_fs0),hl
        ld a,6                       ; allocate a 2-cluster chain
        ld (swt_step),a
        ld bc,2
        call fat_alloc
        jp c,.io
        ld hl,(swt_first)            ; remember the chain head
        ld (swt_h0),hl
        ld hl,(swt_first+2)
        ld (swt_h0+2),hl
        ld a,7                       ; find a free slot
        ld (swt_step),a
        xor a
        call dir_scan
        jp c,.io
        or a
        jp z,.io                     ; root full: fail
        ld hl,1024                   ; the entry's size = 2 sectors (31HG
        ld (swt_dsiz),hl            ; fix: set AFTER the scan -- dir_scan's
        ld hl,0                      ; .found overwrites swt_dsiz with the
        ld (swt_dsiz+2),hl           ; slot's stale bytes, so the old
                                    ; pre-scan 1024 never reached the
                                    ; entry: size read back 0 -> $FF1B)
        ld a,8
        ld (swt_step),a
        call dir_make
        jp c,.io
        ld a,9                       ; verify: lookup must find it
        ld (swt_step),a
        ld a,1
        call dir_scan
        jp c,.io
        or a
        jp z,.io
        ld a,10                      ; first cluster matches the head?
        ld (swt_step),a
        ld hl,(swt_dclu)
        ld de,(swt_h0)
        or a
        sbc hl,de
        jp nz,.io
        ld hl,(swt_dclu+2)
        ld de,(swt_h0+2)
        or a
        sbc hl,de
        jp nz,.io
        ld a,11                      ; size matches?
        ld (swt_step),a
        ld hl,(swt_dsiz)
        ld de,1024
        or a
        sbc hl,de
        jp nz,.io
        ld a,12                      ; chain link 1: get(head) = a valid
        ld (swt_step),a              ; link (not 0, not EOC)
        ld hl,(swt_h0)
        ld (k_cclu),hl
        ld hl,(swt_h0+2)
        ld (k_cclu+2),hl
        call fat_get_entry
        jp c,.io
        ld hl,(swt_val)              ; zero?
        ld a,l
        or h
        jp z,.io
        ld a,(k_fattype)             ; EOC?
        cp 16
        jr nz,.c32
        ld a,(swt_val+1)
        cp $FF
        jp nc,.io
        jr .gotc2
.c32:   ld a,(swt_val+3)
        or a
        jp nz,.io
.gotc2: ld hl,(swt_val)              ; c2 := the second cluster
        ld (swt_c2),hl
        ld hl,(swt_val+2)
        ld (swt_c2+2),hl
        ld a,13                      ; chain link 2: get(c2) = EOC
        ld (swt_step),a
        ld hl,(swt_c2)
        ld (k_cclu),hl
        ld hl,(swt_c2+2)
        ld (k_cclu+2),hl
        call fat_get_entry
        jp c,.io
        ld a,(k_fattype)
        cp 16
        jr nz,.c32e
        ld a,(swt_val+1)
        cp $FF
        jr c,.io
        ld a,(swt_val)
        cp $F8
        jr c,.io
        jr .verase
.c32e:  ld a,(swt_val+3)
        or a
        jr z,.io
.verase:ld a,14                      ; erase (dir_scan's outputs are still
        ld (swt_step),a              ; in the cells: fat_get_entry clobbered
        call swt_erase               ; only k_secbuf, and swt_erase
        jp c,.io                     ; re-reads swt_dsec)
        ld a,15                      ; verify gone: lookup must miss
        ld (swt_step),a
        ld a,1
        call dir_scan
        jp c,.io
        or a
        jr nz,.io
        ld a,16                      ; the head's entry must be free
        ld (swt_step),a
        ld hl,(swt_h0)
        ld (k_cclu),hl
        ld hl,(swt_h0+2)
        ld (k_cclu+2),hl
        call fat_get_entry
        jp c,.io
        ld a,(swt_val)
        or a
        jr nz,.io
        ld a,(swt_val+1)
        or a
        jr nz,.io
        ld a,17                      ; FSInfo back to the snapshot?
        ld (swt_step),a
        call fsinfo_get
        jp c,.io
        ld de,(swt_fs0)
        or a
        sbc hl,de
        jr nz,.io
        xor a                         ; pass: A = 0, CF = 0
        ld (k_ret),a                ; 31HW: the module owns k_ret now
        ld (k_ret+1),a               ; (k_modrun no longer zeroes it)
        ret
.io:    ld a,(swt_step)              ; A = $10 + phase: the USR result
        add a,$10                    ; names the failing step (31HD)
        scf
        ret

; ---- module scratch ------------------------------------------------
swt_val:    BLOCK 4, 0              ; FAT entry value (get/set)
swt_dir:    db 0                     ; fsinfo_adj direction
swt_want:   dw 0                     ; fat_alloc: clusters wanted
swt_cnt:    dw 0                     ; fat_alloc: found so far
swt_left:   dw 0                     ; fat_alloc: links left
swt_clu:    BLOCK 4, 0              ; fat_alloc: running cluster number
swt_sec:    dw 0                     ; fat_alloc: FAT sector index
swt_first:  BLOCK 4, 0              ; fat_alloc: the chain head
swt_lst:    BLOCK 512, 0             ; fat_alloc: up to 128 clusters
swt_free:   dw 0                     ; fat_free_chain: freed count
swt_guard:  dw 0                     ; fat_free_chain: step guard
swt_nxt:    BLOCK 4, 0              ; fat_free_chain: next cluster
swt_mode:   db 0                     ; dir_scan mode
swt_secs:   dw 0                     ; dir_scan: sectors left in the run
swt_dsec:   BLOCK 4, 0              ; dir_scan: entry's sector LBA
swt_doff:   dw 0                     ; dir_scan: entry's byte offset
swt_dclu:   BLOCK 4, 0              ; dir_scan: entry's first cluster
swt_dsiz:   BLOCK 4, 0              ; dir_scan: entry's size
swt_fs0:    dw 0                     ; swt2_main: FSInfo snapshot
swt_step:    db 0                     ; swt2_main: phase number (1..17)
swt_h0:     BLOCK 4, 0              ; swt2_main: the chain head
swt_c2:     BLOCK 4, 0              ; swt2_main: the second cluster
swt_nm11:   DB "SWTEST  TAP"         ; the 11-byte throwaway name
        ASSERT $ - swt_nm11 == 11
swt_sav: dw 0                       ; round 1's stashed sector sum

; ---- 31HI: phase 4 -- the TAP builder + the x=23 probe -------------------
; The TAP file layout (mktap.py is the reference): block1 = length word
; $0013, flag $00, a 17-byte program header (type 0, 10-char name,
; datalen, param1 $8000 = no autostart, param2 = the line-chain
; length), parity; block2 = length word, flag $FF, the payload, parity.
; That is a 24-byte PREFIX TEMPLATE (swt_tap) + the caller's
; PROG..VARS-1 payload (the program lines incl. the $80 terminator --
; the stock SAVE area) + one trailing parity byte.

; swt3_fill: HL = destination; emit the NEXT 512 file bytes from the
; emitter state (swt_tapc = template bytes consumed, swt_src/swt_plft
; = payload cursor/bytes left, swt_pend/swt_p2 = the trailing parity),
; zero-filling the sector tail past EOF -- the write and the verify
; passes therefore re-emit identical sectors.
swt3_fill:
        ld (swt_dstp),hl
        ld hl,512
        ld (swt_n),hl
        ld a,(swt_tapc)             ; part 1: the template (<= 24 bytes)
        cp 24
        jr z,.p2
        ld e,a
        ld d,0
        ld hl,swt_tap
        add hl,de                   ; HL = swt_tap + tapc
        ld a,24
        sub e                       ; A = template bytes left
        ld c,a
        ld b,0
        push bc
        ld de,(swt_dstp)
        ldir                        ; (DE) := (HL): template -> dest
        ld (swt_dstp),de
        ld a,24
        ld (swt_tapc),a
        pop de                     ; DE = n
        ld hl,(swt_n)
        or a
        sbc hl,de
        ld (swt_n),hl
.p2:    ld hl,(swt_plft)            ; part 2: the payload
        ld a,h
        or l
        jr z,.p3
        ld de,(swt_n)
        or a
        sbc hl,de                   ; plft - n
        jr nc,.big                  ; plft >= n: copy n bytes
        add hl,de                   ; plft < n: copy plft
        ld b,h
        ld c,l
        jr .pc
.big:   ld b,d
        ld c,e
.pc:    push bc
        ld hl,(swt_src)
        ld de,(swt_dstp)
        ldir                        ; (DE) := (HL): payload -> dest
        ld (swt_src),hl
        ld (swt_dstp),de
        pop de
        ld hl,(swt_plft)
        or a
        sbc hl,de
        ld (swt_plft),hl
        ld hl,(swt_n)
        or a
        sbc hl,de
        ld (swt_n),hl
.p3:    ld a,(swt_pend)             ; part 3: the trailing parity byte
        or a
        jr z,.p4
        ld hl,(swt_n)               ; 31HJ overflow fix: the sector must
        ld a,h                      ; have room -- the old code wrote
        or l                        ; the parity one byte PAST the 512-
        ret z                       ; byte buffer when the payload ended
                                    ; exactly on a sector boundary
        xor a
        ld (swt_pend),a
        ld hl,(swt_dstp)
        ld a,(swt_p2)
        ld (hl),a
        inc hl
        ld (swt_dstp),hl
        ld hl,(swt_n)
        dec hl
        ld (swt_n),hl
.p4:    ld hl,(swt_n)               ; part 4: zero-fill the tail
        ld a,h
        or l
        ret z
        ld de,(swt_dstp)
        xor a
.fil:   ld (de),a
        inc de
        dec hl
        ld a,h
        or l
        ret z
        xor a
        jr .fil

; swt_nsec: k_csec++ (32-bit)
swt_nsec:
        ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        ret nz
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
        ret

; swt_fdec: swt_frem -= 512.  Z: hit zero; C: went past (the last file
; sector was a partial one) -- both mean the walk is done.
swt_fdec:
        ld hl,(swt_frem)
        ld de,512
        or a
        sbc hl,de
        ld (swt_frem),hl
        ret

; swt3_chk: A = the phase about to run -- stores it in swt_step and
; enforces the CUTOFF (k_swtcut, from POKE 23297 before USR 1294
; x=23): phases 1..K-1 run, then a CLEAN pass (CF=0); 255 = run all
; (MTTEST pokes 255).  31HK: the cutoff now actually bites -- every
; caller does `jp nc,.pass` right after the call (the 31HJ build
; ignored the CF, so every K ran the full probe; the bisect was dead).
; A cutoff run survives crashes no witness can, so a few runs name
; the crashing phase exactly.
swt3_chk:
        ld (swt_step),a
        ld hl,k_swtcut
        cp (hl)
        ret c                       ; phase < cutoff: run on
        xor a                       ; cutoff reached: clean pass
        ret

; swt3_main: the x=23 probe -- build the CALLER's program (PROG..VARS-1,
; the stock SAVE area; the caller's own map stays live through the
; syscall, so no twin windows are needed) as a TAP file on card 1
; ("SWTEST2 TAP"), create the dir entry, read the whole chain back and
; byte-compare every sector against a re-emitted copy, then erase
; (net-zero).  A = 0 / CF = 0 pass; CF = 1 fail with A = $30+swt_step:
; $31 sd_init, $32 fat_init, $33 heal scan, $34 heal erase,
; $35 fsinfo snapshot, $36 guards + template build, $37 fat_alloc,
; $38 write walk, $39 free-slot scan, $3A dir_make, $3B verify scan
; (a CLEAN miss), $3C first-cluster compare, $3D size compare,
; $3E read-back walk (IO or mismatch), $3F erase, $40 gone scan,
; $41 fsinfo net-zero.  31II hunt codes: $42 = the phase-$12 read-back
; gate (dir_make's entry does not read back), $43 = the phase-$13
; verify READ failure (dir_scan CF), kept apart from the clean $3B.
; 31HL SAVE MODE (k_swtmode=1, entered from k_sys_save): k_name comes
; from the caller, the heal doubles as the same-name overwrite erase,
; and the probe-only phases skip: no fsinfo snapshot, no read-back
; walk, no erase, no gone scan, no net-zero -- the file stays on the
; card.  Everything else (guards, build, alloc, write walk, dir_make,
; verify + compares) runs identically, so a failing SAVE names its
; step with the same $30+phase code.
; 1e PHASE A: a CODE save (k_sys_save staged k_ldtype=1 + k_ldstart/
; k_ldlen) branches inside phase 6: the payload is the caller's live
; start..start+len-1 (capped below $E000: slot 7 is page 17 here) and
; the header is type 3 with param1 = start, param2 = 0 (the stock
; header table).  The probe (k_swtmode=0) and a BASIC save keep the
; stock PROG..VARS-1 flow and the type-0 template.
swt3_main:
        ld a,1
        call swt3_chk
        jp nc,.pass
        call sd_init
        jp c,.io
        ld a,2
        call swt3_chk
        jp nc,.pass
        call fat_init
        jp c,.io
        ld a,(k_swtmode)             ; 31IQ: ONLY mode 1 (a real SAVE --
        cp 1                        ; k_sys_save already set k_name)
        jr z,.keepnm               ; keeps its name. Mode 0 (probe) AND
        ld hl,swt3_nm11              ; mode 2 (CODE probe) both copy --
        ld de,k_name                ; the entry no longer does, its slot-7
        ld bc,11                   ; read hit the caller's page, not 17.
        ldir
.keepnm:
        ld a,3
        call swt3_chk
        jp nc,.pass
        ld a,1
        call dir_scan
        jp c,.io
        or a
        jr z,.clean
        ld a,4
        call swt3_chk
        jp nc,.pass
        call swt_erase
        jp c,.io
.clean: ld a,5                      ; snapshot the free count
        call swt3_chk
        jp nc,.pass
        ld a,(k_swtmode)             ; 31HL: a real SAVE (mode 1) is not
        cp 1                         ; net-zero -- skip the snapshot
        jr z,.guard                  ; (1e: mode 2 = CODE probe keeps it)
        call fsinfo_get
        jp c,.io
        ld (swt_fs0),hl
.guard:  ld a,6                     ; guards + the TAP prefix build
        call swt3_chk
        jp nc,.pass
        ld a,(k_swtmode)            ; 1e: the x=23 probe (mode 0) always
        or a                        ; saves the BASIC program; a real
        jr z,.bas6                  ; SAVE branches on the staged
        ld a,(k_ldtype)             ; k_sys_save type (0 BASIC/1 CODE/
        or a                        ; 2-3 DATA, phase C)
        jr z,.bas6
        cp 2
        jr nc,.dat6
        ; --- CODE save: payload = start..start+len-1 off the caller's
        ; live map (the caller's slots 0-6 stay mapped through the run).
        ; Slot 7 is page 17 here, so a block reaching $E000 is unreadable:
        ; cap start+len at $E000 -- the same class as the engine's 31HW
        ; load-span cap.  len=0 refuses (a descriptor the stock ROM
        ; never hands a SAVE)
        ld hl,(k_ldlen)
        ld a,h
        or l
        jp z,.io
        ld de,(k_ldstart)
        add hl,de
        jp c,.io                    ; start+len wraps past $FFFF
        ld a,h
        cp $E0
        jp nc,.io                   ; reaches slot 7: unreadable here
        ld a,1
        ld (swt_code),a             ; template: type-3 CODE header
        ld hl,(k_ldstart)
        ld (swt_src),hl
        ld hl,(k_ldlen)
        ld (swt_plft),hl
        ld (swt_total),hl           ; = payload (drives the header words)
        jr .term
.dat6:  ; --- DATA save (1e phase C): payload = the caller's array data
        ; block at k_ldstart (the trampoline's HL = the stock LD-CONT
        ; pointer), k_ldlen bytes -- the VARS entry body without its
        ; letter/length head.  swt_code = k_ldtype (2 numeric / 3
        ; char), mapping to the stock header types 1/2 in the template
        ; below.  Same $E000 cap as CODE (slot 7 is page 17 here),
        ; len=0 refuses (a null array the stock ROM never hands us)
        ld hl,(k_ldlen)
        ld a,h
        or l
        jp z,.io
        ld de,(k_ldstart)
        add hl,de
        jp c,.io                    ; start+len wraps past $FFFF
        ld a,h
        cp $E0
        jp nc,.io                   ; reaches slot 7: unreadable here
        ld a,(k_ldtype)
        ld (swt_code),a             ; template: header type = type-1
        ld hl,(k_ldstart)
        ld (swt_src),hl
        ld hl,(k_ldlen)
        ld (swt_plft),hl
        ld (swt_total),hl
        jr .term                    ; 31IY: .dat6 MUST NOT fall into
                                    ; .bas6 -- the fall-through zeroed
                                    ; swt_code and re-staged the whole
                                    ; program as the payload (the 12441-
                                    ; byte type-0 DTSTN.TAP; the CODE
                                    ; branch always had this jump)
.bas6:  xor a
        ld (swt_code),a
        ld hl,(PROG_SV)             ; the stock SAVE area: PROG..VARS-1
        ld (swt_src),hl
        ld hl,(VARS_SV)
        ld de,(swt_src)
        or a
        sbc hl,de
        jp c,.io                    ; VARS < PROG: broken plate
        jp z,.io                    ; empty program
        ld (swt_plft),hl
        ld (swt_total),hl           ; = payload (drives the header words)
        ld a,(swt_src+1)            ; PROG >= $4000
        cp $40
        jp c,.io
        ld a,h                      ; payload <= $7FFF (H = payload hi
        cp $80                      ; after the sbc above -- NOT VARS hi)
        jp nc,.io
        ; --- the terminator rule (the machine ground truth TAPTST.TAP:
        ; the body = chain + the $80 chain terminator).  In the LOADED
        ; state that $80 sits at VARS-1 and the payload already ends
        ; with it.  In the TYPED state VARS points AT the single $80
        ; (it doubles as the empty-vars terminator), so the payload is
        ; one byte short: include it.  Neither holds $80 = broken plate
        ; (the stock loaders expect the terminator IN the stream: a
        ; file without it shows a trailing artifact on a stock ROM).
        ld hl,(VARS_SV)
        dec hl
        ld a,(hl)
        cp $80
        jr z,.term                   ; VARS-1 = $80: already included
        inc hl                       ; HL = VARS
        ld a,(hl)
        cp $80
        jp nz,.io                    ; no terminator anywhere: broken
        ld hl,(swt_plft)
        inc hl
        ld (swt_plft),hl
        ld (swt_total),hl
.term:  ; --- the 24-byte TAP prefix template (DE = cursor) ---
        ld de,swt_tap
        ld a,$13
        ld (de),a
        inc de
        xor a
        ld (de),a                   ; [0-1] block1 length = 19
        inc de
        ld (de),a                   ; [2] flag $00
        inc de
        ld a,(swt_code)             ; 1e/phase C: header type byte --
        or a                        ; 0 BASIC, 3 CODE, and the DATA
        jr z,.tty0                  ; types 2/3 = numeric/char array
        cp 1                        ; -> the stock header types 1/2
        jr z,.ttyc
        dec a                       ; 2 -> 1 numeric, 3 -> 2 char
        jr .tty
.ttyc:  ld a,3                      ; CODE
        jr .tty
.tty0:  xor a
.tty:   ld (de),a                   ; [3] type: 0 prog, 3 code, 1/2 array
        inc de
        ld hl,k_name                ; [4-11] the 8.3 base field...
        ld bc,8
        ldir                        ; (DE) := (HL)
        ld a,' '
        ld (de),a                   ; [12-13] ...padded to 10 chars
        inc de
        ld (de),a
        inc de
        ld hl,(swt_total)           ; [14-15] datalen = payload
        ld a,l
        ld (de),a
        inc de
        ld a,h
        ld (de),a
        inc de
        ld a,(swt_code)             ; 1e/phase C: param1/param2 diverge
        or a
        jr z,.p1b
        cp 1
        jr z,.p1c
        ; DATA: param1 = {0, the array name letter} (the stock leaves
        ; param1 lo unset; the letter rides (IX+$0E)), param2 = 0
        xor a
        ld (de),a                   ; [16] param1 lo = 0
        inc de
        ld a,(k_datnm)
        ld (de),a                   ; [17] param1 hi = the array letter
        inc de
        xor a
        ld (de),a                   ; [18] param2 = 0 (unused)
        inc de
        ld (de),a                   ; [19]
        inc de
        jr .p2d
.p1c:   ld hl,(k_ldstart)
        ld a,l
        ld (de),a                   ; [16] CODE: param1 lo = start (the
        inc de                      ; bare LOAD CODE target)
        ld a,h
        ld (de),a                   ; [17] CODE: param1 hi
        inc de
        xor a
        ld (de),a                   ; [18] CODE: param2 = 0 (unused in
        inc de                      ; code headers per the stock table)
        ld (de),a                   ; [19]
        inc de
        jr .p2d
.p1b:   ; 10a: a real BASIC SAVE (mode 1) writes the staged auto-start
        ; LINE number into param1 -- k_ldstart = the descriptor param1
        ; the stock SA-LINE/SA-ALL path put there ($xx80 = no auto-start,
        ; the stock convention; the loader tests bit 6-7 of the hi byte
        ; via k_fixup_prog's and $C0).  The x=23 probe (mode 0) keeps
        ; the stock $0080 default (no auto-start).
        ld a,(k_swtmode)
        dec a
        ld hl,$8000
        jr nz,.p1bn
        ld hl,(k_ldstart)
.p1bn:  ld a,l
        ld (de),a                   ; [16] param1 lo (LINE number lo)
        inc de
        ld a,h
        ld (de),a                   ; [17] param1 hi (LINE number hi;
        inc de                      ; bit 7 set = no auto-start)
        ld hl,(swt_total)
        dec hl
        ld a,l
        ld (de),a                   ; [18] param2 = payload - 1
        inc de
        ld a,h
        ld (de),a                   ; [19] (the line-chain length)
        inc de
.p2d:   xor a                       ; [20] parity1 = XOR of [2..19]
        ld hl,swt_tap+2
        ld b,18
.prr:   xor (hl)
        inc hl
        djnz .prr
        ld (de),a
        inc de
        ld hl,(swt_total)           ; [21-22] block2 length = payload+2
        ld bc,2                     ; = flag + payload + parity (the TAP
        add hl,bc                   ; convention and the TAPTST.TAP ground
                                    ; truth: 180+2 = 182.  31HR: this was
                                    ; +3 -- every saved file claimed one
                                    ; byte more than its block held: the
                                    ; stock ROM tolerated the over-read,
                                    ; the x=23 byte-compare is internally
                                    ; consistent, but the load engine's
                                    ; stage-10 check (W == datalen+2, the
                                    ; machine convention) rejected every
                                    ; SAVE-made file (pmark's stage-10
                                    ; 65290 on both drive-1 files)
        ld a,l
        ld (de),a
        inc de
        ld a,h
        ld (de),a
        inc de
        ld a,$FF
        ld (de),a                   ; [23] flag $FF
        ; --- parity2 = $FF XOR every payload byte ---
        ld d,$FF
        ld hl,(swt_src)
        ld bc,(swt_total)
.pl:    ld a,(hl)
        xor d
        ld d,a
        inc hl
        dec bc
        ld a,b
        or c
        jr nz,.pl
        ld a,d
        ld (swt_p2),a
        ; --- file size + cluster count ---
        ld hl,(swt_total)
        ld de,25
        add hl,de
        ld (swt_frem),hl
        ld (swt_total),hl           ; now the FILE size (dir entry)
        ld a,(k_spc)
        cp 128
        jr nz,.sp1
        ld hl,1                     ; one 64K cluster covers any file
        ld (swt_ncl),hl
        jr .spdone
.sp1:   ld l,a
        ld h,0
        ld b,9                      ; cb = k_spc * 512
.dbl:   add hl,hl
        djnz .dbl
        ld (swt_cb),hl
        ld bc,0
        ld hl,0
.cl:    ld de,(swt_cb)              ; clusters = ceil(frem / cb)
        add hl,de
        inc bc
        push hl                     ; 31KY: the sbc below DESTROYED the
        ld de,(swt_frem)            ; accumulator (hl := hl-frem mod 64K),
        or a                        ; so the loop could never count past 2
        sbc hl,de                   ; (ncl=2 for every multi-cluster file:
        pop hl                      ; pop keeps the flags) -- invisible on
        jr c,.cl                    ; pmark's card (32K clusters, ncl=1) but
        ld a,b                      ; fatal on any small-cluster FAT32
        or a
        jp nz,.io                   ; > 255 clusters
        ld a,c
        cp 129
        jp nc,.io                   ; fat_alloc caps at 128
        ld (swt_ncl),bc
.spdone: ld a,7
        call swt3_chk
        jp nc,.pass
        ld bc,(swt_ncl)
        call fat_alloc
        jp c,.io
        ; --- the write walk: emit + write every file sector ---
        ld a,8
        call swt3_chk
        jp nc,.pass
        xor a
        ld (swt_tapc),a
        ld a,1
        ld (swt_pend),a
        ld hl,(swt_first)
        ld (k_cclu),hl
        ld hl,(swt_first+2)
        ld (k_cclu+2),hl
.wcl:   call k_csec_calc
        ld a,(k_spc)
        ld b,a
.wse:   push bc
        ld hl,k_secbuf
        call swt3_fill
        call swt_wsec
        jp c,.io
        call swt_nsec
        pop bc
        call swt_fdec
        jr z,.wdone
        jr c,.wdone
        djnz .wse
        call k_next_cluster
        jp c,.io                    ; EOC with bytes left: short chain
        jr .wcl
.wdone: ld a,9                      ; find a free dir slot
        call swt3_chk
        jp nc,.pass
        xor a
        call dir_scan
        jp c,.io
        or a
        jp z,.io                    ; root full
        ld hl,(swt_total)           ; the FILE size, set AFTER the scan
        ld (swt_dsiz),hl            ; (the 31HG lesson: .found would
        ld hl,0                     ; have overwritten a pre-scan value)
        ld (swt_dsiz+2),hl
        ld a,10
        call swt3_chk
        jp nc,.pass
        call dir_make
        jp c,.io
        ld a,$12                    ; 31II hunt: phase 42 = the read-back
        call swt3_chk               ; gate -- splits the $FF3B verify
        jp nc,.pass                  ; miss into write-side vs scan-side
        call swt_rbgate
        jp c,.io                    ; $FF42: the slot sector does not read
                                    ; back the entry dir_make just wrote
        ld a,11                     ; verify: the lookup must find it
        call swt3_chk
        jp nc,.pass
        ld a,1
        call dir_scan
        jr nc,.vrok                 ; 31II hunt: a verify READ failure
        ld a,$13                    ; gets its own code ($FF43) -- it is
        ld (swt_step),a             ; not the same as a clean miss
        jp .io
.vrok:  or a
        jp z,.io                    ; clean miss: $3B verdict, no witness
        ld a,12
        call swt3_chk
        jp nc,.pass
        ld hl,(swt_dclu)            ; first cluster == the chain head?
        ld de,(swt_first)
        or a
        sbc hl,de
        jp nz,.io
        ld hl,(swt_dclu+2)
        ld de,(swt_first+2)
        or a
        sbc hl,de
        jp nz,.io
        ld a,13
        call swt3_chk
        jp nc,.pass
        ld hl,(swt_dsiz)            ; size == the file size?
        ld de,(swt_total)
        or a
        sbc hl,de
        jp nz,.io
        ld a,(k_swtmode)            ; 31HL: a real SAVE (mode 1) keeps
        cp 1                        ; its file -- the read-back walk,
        jp z,.pass                  ; the erase, the gone scan and the
                                    ; net-zero check are probe-only
                                    ; (1e: mode 2 = CODE probe runs all)
        ; --- the read-back walk: byte-compare the whole chain ---
        ld a,14
        call swt3_chk
        jp nc,.pass
        xor a                       ; re-init the emitter
        ld (swt_tapc),a
        ld a,1
        ld (swt_pend),a
        ld a,(swt_code)             ; 1e hunt: a CODE run re-emits its
        or a                        ; own payload source, not PROG
        jr z,.rbs
        ld hl,(k_ldstart)
        jr .rbd
.rbs:   ld hl,(PROG_SV)
.rbd:   ld (swt_src),hl
        ld hl,(swt_total)
        ld de,25
        or a
        sbc hl,de
        ld (swt_plft),hl            ; payload again
        ld hl,(swt_total)
        ld (swt_frem),hl
        ld hl,(swt_first)
        ld (k_cclu),hl
        ld hl,(swt_first+2)
        ld (k_cclu+2),hl
.rcl:   call k_csec_calc
        ld a,(k_spc)
        ld b,a
.rse:   push bc
        call sd_read_ksec
        jp c,.io
        ld hl,swt_lst               ; the expected sector into swt_lst
        call swt3_fill              ; (the emitter is deterministic)
        ld hl,k_secbuf
        ld de,swt_lst
        ld bc,512
.cmp:   ld a,(de)
        cp (hl)
        jp nz,.io
        inc hl
        inc de
        dec bc
        ld a,b
        or c
        jr nz,.cmp
        call swt_nsec
        pop bc
        call swt_fdec
        jr z,.rdone
        jr c,.rdone
        djnz .rse
        call k_next_cluster
        jp c,.io
        jr .rcl
.rdone: ld a,15                     ; erase: net-zero on the card
        call swt3_chk
        jp nc,.pass
        call swt_erase
        jp c,.io
        ld a,16
        call swt3_chk
        jp nc,.pass
        ld a,1                      ; the lookup must miss now
        call dir_scan
        jp c,.io
        or a
        jp nz,.io
        ld a,17
        call swt3_chk
        jp nc,.pass
        call fsinfo_get              ; FSInfo back to the snapshot?
        jp c,.io
        ld de,(swt_fs0)
        or a
        sbc hl,de
        jr nz,.io
.pass:  xor a                       ; pass: A = 0, CF = 0
        ld (k_ret),a                ; 31HW: the module owns k_ret now
        ld (k_ret+1),a               ; (k_modrun no longer zeroes it)
        ret
.io:    ld a,(swt_step)             ; A = $30 + phase: the USR result
        add a,$30                   ; names the failing step (31HI)
        scf
        ret

; swt_rbgate (31II hunt): right after dir_make, k_csec still addresses
; the slot's sector (dir_scan mode 0 left it there) -- read it back and
; require the 11 k_name bytes at swt_doff, the exact bytes dir_make
; just wrote.  CF=1 -> swt_step $12 -> USR $FF42: the write(s) did not
; land in the sector the reads serve (write side).  A read CF here
; (the agreeing read refuses to converge) also reports $FF42 -- with
; cat1 now passing, a clean content mismatch is the expected shape.
swt_rbgate:
        call sd_read_ksec
        ret c
        ld hl,k_secbuf
        ld de,(swt_doff)
        add hl,de
        ld de,k_name
        ld b,11
.cmp:   ld a,(de)
        cp (hl)
        jr nz,.bad
        inc de
        inc hl
        djnz .cmp
        or a
        ret
.bad:   scf
        ret

; ---- swt_recl (1e phase C): reclaim a VARS entry, the stock RECLAIM-2
; shape.  HL = entry start, BC = size.  Bumps every dynamic word
; ($5C4B..$5C65) whose value is above the entry start by -size (the
; same walk k_mkroom runs, module-side because the ROM walk is not
; separately callable), then slides [entry+size..STKEND-1] down to the
; entry start (dest < src: the forward ldir is overlap-safe).
swt_recl:
        ld (k_addr),hl              ; the walk's compare pos
        ld a,b
        cpl
        ld h,a
        ld a,c
        cpl
        ld l,a
        inc hl                      ; HL = -size
        ld (k_ldlen),hl
        push hl
        ld hl,$5C4B
        ld b,14
.srw:   ld e,(hl)
        inc hl
        ld d,(hl)
        dec hl                      ; HL = the word's address, DE = value
        push hl
        ld hl,(k_addr)
        or a
        sbc hl,de                   ; CF = pos < value
        ld hl,(k_ldlen)
        jr nc,.srk                  ; value <= pos: untouched
        add hl,de
        ex de,hl                    ; DE = value - size
.srk:   pop hl
        ld (hl),e
        inc hl
        ld (hl),d
        inc hl
        djnz .srw
        ; --- slide: [entry+size .. STKEND_orig) -> [entry .. ).  The
        ; walk above already dropped STKEND by size, so the byte count
        ; = post-walk STKEND - entry (= original STKEND - source).  The
        ; 31IZ form read the post-walk STKEND against the source -- the
        ; count came out 2*size too small, the guard always tripped and
        ; the slide never ran, leaving the stale old entry ahead of the
        ; new one (d(1) read the stale header, deeper lookups derailed,
        ; and the new entry's mkroom zeroed the $80 chain terminator);
        ; it also had LDIR's HL/DE swapped (an upward copy).  LDIR wants
        ; HL = source, DE = dest; source = entry-(-size).
        ld hl,(STKEND_SV)           ; post-walk STKEND
        ld de,(k_addr)              ; entry
        or a
        sbc hl,de                   ; HL = count
        ld b,h
        ld c,l                      ; BC = count (pop/ld keep the flags)
        pop de                      ; DE = -size (balance the walk push)
        jr c,.srdone                ; corrupt: entry above STKEND
        ld a,b
        or c
        jr z,.srdone                ; nothing above the entry: no move
        ld hl,(k_addr)              ; HL = entry
        or a
        sbc hl,de                   ; HL = entry-(-size) = source
        ld de,(k_addr)              ; DE = dest = entry
        ldir
.srdone: ret

swt3_nm11:  DB "SWTEST2 TAP"         ; the 11-byte throwaway name
        ASSERT $ - swt3_nm11 == 11
swt_code:   db 0                     ; 1e: 0 = BASIC, 1 = CODE, 2/3 = DATA
swt_tap:    BLOCK 24, 0             ; the TAP prefix template
swt_tapc:   db 0                     ; swt3_fill: template bytes consumed
swt_dstp:   dw 0                     ; swt3_fill: destination cursor
swt_n:      dw 0                     ; swt3_fill: bytes left this sector
swt_src:    dw 0                     ; swt3_fill: payload source cursor
swt_plft:   dw 0                     ; swt3_fill: payload bytes left
swt_p2:     db 0                     ; swt3_fill: the trailing parity byte
swt_pend:   db 0                     ; swt3_fill: parity still pending
swt_frem:   dw 0                     ; swt3_main: file bytes left (walk)
swt_total:  dw 0                     ; swt3_main: payload, then file size
swt_cb:     dw 0                     ; swt3_main: bytes per cluster
swt_ncl:    dw 0                     ; swt3_main: clusters needed

; swt4_main (x=24, 31HQ): the load-stage witness.  k_ldstage keeps the
; number of the check the LAST k_load_engine run died at (15 = success);
; the module returns it via the .wtfail path, so the caller sees
; BC = $FF00|stage -- POKE 23296,24: PRINT USR 1294 right after a failed
; LOAD names the failing check (65295 = stage 15 = clean).  Side effect:
; the probe sets k_lasterr := stage.
swt4_main:
        ld a,(k_ldstage)
        scf
        ret

; swt5_main (the ERASE keyword module, 31HT): k_name holds the target
; (k_sys_erase built it, .TAP default included).  sd_init + fat_init,
; then dir_scan mode 1 (match): A = 0 = no such file -> ERR_NOFILE.
; A hit hands the located entry (swt_dsec/doff/dclu) to swt_erase, which
; frees the cluster chain (FSInfo += freed) and $E5s the entry -- the
; same machinery the x=22/x=23 heal passes are proven with on both
; FAT16 and FAT32 cards.  CF = 1 + A = ERR code on failure; A = 0,
; CF = 0 on success (k_modrun reports BC = 0; k_sys_fail the
; $FF00|code).
swt5_main:
        call sd_init
        jp c,.io
        call fat_init
        jp c,.io
        ld a,1
        call dir_scan              ; mode 1: match k_name
        jp c,.io
        or a
        jr z,.nf
        call swt_erase             ; free chain + $E5 the located entry
        jp c,.io
        xor a
        ld (k_ret),a                ; 31HW: the module owns k_ret now
        ld (k_ret+1),a
        ret
.nf:    ld a,ERR_NOFILE
        scf
        ret
.io:    ld a,ERR_IO
        scf
        ret

; ===========================================================================
; Part 3.6 -- 31HW (roadmap 1d): the SD/FAT core + the CAT walks +
; the LOAD ENGINE, transplanted from page 16 (their old home there
; keeps a pointer comment).  Every FAT/SD instruction now runs on
; page 17.  The walks write the caller's plate (slot 2 stays live
; during a module run) exactly as before; the engine calls the
; plate/fixup helpers on page 16 back through slot 1 (k_put_tgt /
; k_rd_prog / k_fixup_prog; k_mkroom lives in the ROM, slot 0) and
; reads the cells (k_secbuf/k_hdr/the FAT cluster) the same way --
; the proven dir_scan pattern.  ONE behavioural change: the write
; span is capped below $E000 (two guards in k_load_engine), because
; slot 7 holds THIS page during the run -- a 33K+ payload or a
; workspace move crossing $E000 is refused with ERR_BADST instead
; of scribbling over the module.
; ===========================================================================
; Lists the first 16 regular files into the caller's buffer at $5B00
; (16 entries x 14 bytes: 11-byte 8.3 name + CR + 2-byte size LE; count
; at $5BE0, returned in BC).  $FF05 on card/FAT failure.  The CAT
; keyword no longer goes through here: it calls fn 15 (k_sys_catl) in
; 16-entry chunks instead, so this path stays exact 185 behaviour.
swt6_main:                       ; fn 14 (CAT_TAP / USR 1477): the fill walk
        call sd_init
        jp c,.io
        call fat_init
        jp c,.io
        xor a
        ld (k_catmode),a             ; fill mode: append up to 16, stride 14
        ld (k_catn),a
.walk:  ld hl,PB_TARGET             ; $5B00: CAT buffer base (caller's plate)
        ld (k_catp),hl
        ld a,(k_fattype)
        cp 16
        jr z,.f16
        ld hl,(k_rootclu)          ; FAT32: walk the root cluster chain
        ld (k_cclu),hl
        ld hl,(k_rootclu+2)
        ld (k_cclu+2),hl
.ch:    call k_csec_calc
        ld a,(k_spc)
        ld b,a
.cs:    push bc
        call k_cat_sec
        pop bc
        jr c,.io
        ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        jr nz,.nc
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.nc:    djnz .cs
        call k_next_cluster
        jr c,.done
        jr .ch
.f16:   ld hl,(k_rootdir)           ; FAT16: fixed root dir, rootent/16 sectors
        ld (k_csec),hl
        ld hl,(k_rootdir+2)
        ld (k_csec+2),hl
        ld a,(k_rootent)
        ld l,a
        ld a,(k_rootent+1)
        ld h,a
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        ld b,h
        ld c,l
.rs:    push bc
        call k_cat_sec
        pop bc
        jr c,.io
        ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        jr nz,.nc2
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.nc2:   dec bc
        ld a,b
        or c
        jr nz,.rs
.done:  ld a,(k_catn)
        ld ($5BE0),a                ; entry count for the print phase
        ld l,a
        ld h,0
        ld (k_ret),hl               ; BC = count (k_modrun's .done sets
        xor a                        ; k_err; CF = 0: success)
        ret
.io:    ld a,ERR_IO
        scf                         ; $FF05 via k_modrun's .wtfail
        ret

; ---- CAT_LIST (fn 15, CAT keyword): full listing in 8-entry chunks -----
; The cat_tramp loop calls this once per chunk.  In: the survivor index to
; start at (0 = the top of the root) arrives in the caller's plate cell
; $5BE1 -- NOT in HL: the dispatcher's 31DU trap-entry restore clobbers
; HL on the way in, which fn 15 silently re-read as skip=5 on every
; chunk until 31HO (the same 16 entries listed forever).  Out: up to 8
; entries in the caller's $5B00 buffer (6a/6b: 23-byte slots -- the
; 8-char base (the .TAP extension never prints: every listed file is
; one), ' ', a 5-digit right-justified size (leading zeros blended to
; spaces; a size above 65535 prints as *****), ' ', a 7-char
; space-padded type word, CR), count at $5BE0 written on EVERY
; exit (error included), and $5BE1 = the cursor for the next chunk
; (start + entries) on every exit too, so the trampoline never tracks
; state itself.  The type word is left as placeholder spaces by
; .append and filled by the swt7_types pass at the chunk wrap-up
; (.done), which reads each survivor's first sector and parses its
; .TAP header: PROGRAM (type 0) / NUMBERS (type 1) / STRINGS (type 2) /
; SCREEN (type 3, start 16384) / CODE (type 3 otherwise) / CORRUPT
; (type > 3, or a first block that is not a 19-byte $00-flag header --
; including unreadable and empty files).  An .io-truncated chunk keeps
; the placeholder spaces: the listing is about to stop anyway.
; k_catskip drains the survivors below the cursor; the walk early-exits
; when the window is full or the $00 end-of-directory marker appears (Z
; flag from k_cat_sec).  Survivors = regular files only; deleted, LFN
; and volume-label entries never count against the cursor.
swt7_main:                       ; fn 15 (the CAT keyword): the chunk walk
        ld hl,($5BE1)               ; survivor cursor from the caller's
        ld (k_catskip),hl           ; plate (see above: HL is dead as a
        ld (k_catcur),hl            ; parameter carrier since 31DU)
        ld a,(CAT_DRV)              ; the CAT keyword's drive operand
        and 1                       ; (cat_num validated it 0/1; the and
        ld (k_fdrive),a             ; guards a direct fn-15 USR call with
        call k_drvsel               ; a stale plate cell -> drive 0);
                                    ; k_modrun restores the sticky k_sdcs
        ld a,1
        ld (k_catmode),a             ; listing mode: drain skip, stride 12
        xor a
        ld (k_catn),a
        call sd_init
        jp c,.io
        call fat_init
        jp c,.io
        ld hl,PB_TARGET
        ld (k_catp),hl
        ld a,(k_fattype)
        cp 16
        jr z,.f16
        ld hl,(k_rootclu)           ; FAT32: walk the root cluster chain
        ld (k_cclu),hl
        ld hl,(k_rootclu+2)
        ld (k_cclu+2),hl
.ch:    call k_csec_calc
        ld a,(k_spc)
        ld b,a
.cs:    push bc
        call k_cat_sec
        pop bc
        jp c,.io
        jp z,.done                  ; end-of-directory marker
        ld a,(k_catn)
        cp 8
        jp z,.fin                   ; window full: wrap the chunk up
        ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        jr nz,.nc
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.nc:    djnz .cs
        call k_next_cluster
        jp c,.done
        jr .ch
.f16:   ld hl,(k_rootdir)           ; FAT16: fixed root dir, rootent/16 sectors
        ld (k_csec),hl
        ld hl,(k_rootdir+2)
        ld (k_csec+2),hl
        ld a,(k_rootent)
        ld l,a
        ld a,(k_rootent+1)
        ld h,a
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        ld b,h
        ld c,l
.rs:    push bc
        call k_cat_sec
        pop bc
        jr c,.io
        jp z,.done                  ; end-of-directory marker
        ld a,(k_catn)
        cp 8
        jp z,.fin                   ; window full: wrap the chunk up
        ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        jr nz,.nc2
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.nc2:   dec bc
        ld a,b
        or c
        jr nz,.rs
.done:  call swt7_types              ; 6a: fill the chunk's type words. A
                                    ; chunk goes back to cat_tramp (a
                                    ; no-op at count 0; the pass may
                                    ; clobber k_csec/k_cclu freely --
                                    ; every fn-15 call re-walks from the
                                    ; top under the survivor cursor)
        ld a,(k_catn)
        ld ($5BE0),a                ; entries in this chunk
        ld e,a
        ld d,0
        ld hl,(k_catcur)
        add hl,de
        ld ($5BE1),hl               ; cursor for the next chunk
        xor a                        ; CF = 0: chunk delivered, BC = 0
        ld (k_ret),a                 ; (k_modrun's .done sets k_err and
        ld (k_ret+1),a               ; .wtrest restores the sticky card)
        ret
.fin:   jr .done                    ; window full: same wrap-up
.io:    ld a,(k_catn)
        ld ($5BE0),a                ; partial chunk (0 if init failed)
        ld e,a
        ld d,0
        ld hl,(k_catcur)
        add hl,de
        ld ($5BE1),hl               ; the cursor advances on the error
        ld a,ERR_IO                 ; exit too -- a partial count with a
        scf                         ; stale cursor loops cat_tramp forever
        ret                         ; ($FF05 via k_modrun's .wtfail)

; k_cat_sec: read k_csec into k_secbuf, append regular files to the CAT
; buffer (k_catp/k_catn).  CF=1 on read error; Z=1 on the end-of-directory
; marker (the fn-15 walk uses it to stop early; Z is explicit on every
; other exit so a zero attribute byte can never fake it).  31HW: in
; LISTING mode (k_catmode=1, the CAT keyword) only .TAP-extension entries
; are survivors; fill mode (fn 14, CAT_TAP) keeps every regular file.
; 6a: the .append stride is mode-dependent -- fn 14 keeps its exact
; 14-byte 185 entries, the listing writes 23-byte size+type slots and
; side-tables each survivor's first cluster in swt7_tab for the
; swt7_types pass at the chunk wrap-up.
k_cat_sec:
        call sd_read_ksec
        ret c
        ld ix,k_secbuf
        ld b,16
.e:     ld a,(ix+0)
        or a
        jp z,.eod                   ; end of directory
        cp $E5
        jp z,.next                  ; deleted
        ld a,(ix+11)
        cp $0F
        jp z,.next                  ; LFN entry
        bit 3,a
        jp nz,.next                 ; volume label
        ld a,(k_catmode)
        or a
        jr z,.append                ; fn 14 (CAT_TAP): keep every regular file
        ld a,(ix+8)                 ; 31HW (roadmap 1c): the CAT keyword lists
        cp 'T'                      ; .TAP files only -- a non-TAP entry is
        jp nz,.next                 ; not a survivor (it never counts
        ld a,(ix+9)                 ; against the cursor, exactly like the
        cp 'A'                      ; deleted/LFN/label skips above)
        jp nz,.next
        ld a,(ix+10)
        cp 'P'
        jp nz,.next
        ld hl,(k_catskip)           ; listing: drain the cursor first -- a
        ld a,h                      ; survivor below the chunk's start
        or l                        ; index is only skipped, never appended,
        jr z,.append                ; so chunk boundaries stay consistent
        dec hl
        ld (k_catskip),hl
        jp .next
; fn 14 (fill) mode keeps the exact 185 body: 11 name bytes + CR +
; the 2 raw size bytes, stride 14, window 16.  The 6a listing mode
; writes a 23-byte slot and side-tables the entry's first cluster for
; the swt7_types pass (see the swt7_main header for the slot layout
; and the classification).
.append:
        ld a,(k_catmode)
        or a
        jr nz,.lst                  ; 6a: the listing slot
        ld a,(k_catn)
        cp 16
        jp nc,.done                 ; buffer full
        push bc
        push ix
        ld hl,(k_catp)
        ex de,hl                    ; DE = dest
        pop hl                      ; HL = dir entry
        ld bc,11
        ldir                        ; copy 8.3 name; DE = dest+11 (HL is the
                                    ; SOURCE side and now points back into
                                    ; k_secbuf -- writing the CR/sizes
                                    ; through it put them in the sector
                                    ; buffer, leaving buffer zeros that
                                    ; printed as '?' with no newline)
        ld a,$0D                    ; CR after the name: the print phase
        ld (de),a                   ; streams the buffer as one byte block
        inc de
.sz:    ld a,(ix+28)                ; size low (fn 14 mode)
        ld (de),a
        inc de
        ld a,(ix+29)                ; size high
        ld (de),a
        inc de
        ld de,14
        jp .adv
.lst:   ld a,(k_catn)
        cp 8
        jp nc,.done                 ; window full
        push bc
        push ix
        ld hl,(k_catp)
        ex de,hl                    ; DE = dest
        pop hl                      ; HL = dir entry
        ld bc,8
        ldir                        ; the base only: DE = slot+8, HL dead
                                    ; (the .TAP extension never prints:
                                    ; every listed file is a .TAP anyway,
                                    ; pmark 2026-12-18 -- and an 8-char base
                                    ; no longer runs into the size column)
        ld a,' '
        ld (de),a
        inc de                      ; DE = slot+9, the size field
        ld a,(ix+30)                ; a size above 65535 cannot fit the
        or (ix+31)                  ; 5-digit column: ***** instead of a
        jp nz,.ovf                  ; low-word lie
        ld l,(ix+28)
        ld h,(ix+29)
        push de                     ; remember the size field start
        ld bc,10000
        call cat_dig
        add a,'0'
        ld (de),a
        inc de
        ld bc,1000
        call cat_dig
        add a,'0'
        ld (de),a
        inc de
        ld bc,100
        call cat_dig
        add a,'0'
        ld (de),a
        inc de
        ld bc,10
        call cat_dig
        add a,'0'
        ld (de),a
        inc de
        ld a,l
        add a,'0'
        ld (de),a                   ; the units digit at slot+13
        inc de                      ; DE = slot+14, the separator position
        pop hl                      ; HL = slot+9: blend the leading
        ld b,4                      ; zeros to spaces -- the last digit
.bl:    ld a,(hl)                   ; always prints, so 0 shows as "    0"
        cp '0'
        jr nz,.bld
        ld (hl),' '
        inc hl
        djnz .bl
.bld:   ld a,' '
        ld (de),a
        inc de                      ; DE = slot+15, the type field
        ld b,7
.pf:    ld (de),a
        inc de
        djnz .pf                    ; placeholder spaces at +15..+21
        ld a,$0D
        ld (de),a                   ; CR at +22
        ld a,(k_catn)               ; side-table the first cluster (4 B)
        ld l,a                      ; for the swt7_types pass
        ld h,0
        add hl,hl
        add hl,hl                   ; HL = 4*count = &swt7_tab[count]
        ld de,swt7_tab
        add hl,de
        ld a,(ix+26)
        ld (hl),a
        inc hl
        ld a,(ix+27)
        ld (hl),a
        inc hl
        ld a,(k_fattype)
        cp 32
        jr nz,.c16
        ld a,(ix+20)
        jr .ch2
.c16:   xor a
.ch2:   ld (hl),a
        inc hl
        ld a,(k_fattype)
        cp 32
        jr nz,.c16b
        ld a,(ix+21)
        jr .ch2b
.c16b:  xor a
.ch2b:  ld (hl),a
        ld de,23
        jr .adv
.ovf:   ld a,'*'                    ; the overflow path: DE = slot+9
        ld b,5
.ovl:   ld (de),a
        inc de
        djnz .ovl                   ; DE = slot+14, join at the separator
        jr .bld
.adv:   ld hl,(k_catp)
        add hl,de
        ld (k_catp),hl
        ld hl,k_catn
        inc (hl)
        pop bc
.next:  ld de,32
        add ix,de
        dec b
        jp nz,.e
.done:  ld a,1                      ; Z = 0: window full or sector done
        or a
        ret
.eod:   xor a                       ; Z = 1: end-of-directory marker
        ret

; ---------------------------------------------------------------------------
; 6a (roadmap 6a): the CAT type pass + its helpers and data.
; swt7_types fills each buffered entry's type word (slot+15..+21) by
; reading the survivor's first sector and parsing its .TAP header.
; Called ONLY from swt7_main's .done wrap-up, where the dir walk's
; k_csec/k_cclu are dead (every fn-15 call re-walks from the top under
; the survivor cursor), so the per-file cluster/sector state may be
; clobbered freely -- no save/restore needed.  Reads go through the
; same proven primitives the LOAD engine uses (k_csec_calc from the
; side-tabled first cluster, sd_read_ksec into k_secbuf), one 512-byte
; sector per listed file.  Classification (see the swt7_main header):
; header = [19][0][flag $00][type][name 10][len 2][par1 2][par2 2]
; [parity]; type 0 PROGRAM, 1 NUMBERS, 2 STRINGS, 3 CODE -- SCREEN
; when par1 (the CODE start address) is 16384 -- and CORRUPT for a
; type above 3, an empty file (cluster 0), an unreadable first
; sector, or a first block that is not a header.  The type pass never
; fails the listing: a bad file just reads CORRUPT.
; ---------------------------------------------------------------------------
swt7_types:
        ld a,(k_catn)
        or a
        ret z
        ld (swt7_left),a
        ld ix,swt7_tab               ; the side table, filled by .append
        ld de,PB_TARGET+15          ; entry 0's type field in the plate
.tl:    ld a,(ix+0)                 ; an empty file has cluster 0: no
        or (ix+1)                   ; read, straight to CORRUPT
        or (ix+2)
        or (ix+3)
        jr z,.corr
        ld a,(ix+0)                 ; the file's first cluster -> k_cclu
        ld (k_cclu),a
        ld a,(ix+1)
        ld (k_cclu+1),a
        ld a,(ix+2)
        ld (k_cclu+2),a
        ld a,(ix+3)
        ld (k_cclu+3),a
        push de                     ; 6a fix: k_csec_calc/sd_read_ksec own
                                    ; DE (the LOAD engine never needs it live)
                                    ; -- without this the .wr ldir sprayed
                                    ; the type words over the ROM page at
                                    ; $0807+26*i (the FAT16 CAT freeze)
        call k_csec_calc
        call sd_read_ksec
        pop de
        jr c,.corr
        ld hl,k_secbuf
        ld a,(hl)                   ; the first block must be a header:
        cp 19                       ; length 19 = flag+17+parity
        jr nz,.corr
        inc hl
        ld a,(hl)
        or a                        ; length hi 0
        jr nz,.corr
        inc hl
        ld a,(hl)
        or a                        ; the $00 header flag (a $FF data
        jr nz,.corr                 ; flag = a headerless tap)
        inc hl
        ld a,(hl)                   ; the type byte
        cp 3
        jr z,.code
        or a
        jr z,.tprog
        cp 1
        jr z,.tnum
        cp 2
        jr z,.tstr
        jr .corr                    ; a type above 3: unknown -> CORRUPT
.code:  ld hl,k_secbuf+16            ; par1: the CODE start address
        ld a,(hl)
        or a
        jr nz,.tcod
        inc hl
        ld a,(hl)
        cp $40
        jr z,.tscr
.tcod:  ld hl,tw_code
        jr .wr
.tscr:  ld hl,tw_scr
        jr .wr
.tprog: ld hl,tw_prog
        jr .wr
.tnum:  ld hl,tw_num
        jr .wr
.tstr:  ld hl,tw_str
        jr .wr
.corr:  ld hl,tw_corr
.wr:    ld bc,7
        ldir                        ; DE = the next type field - 16
        ld hl,16
        add hl,de
        ex de,hl                    ; DE = the next entry's type field
        inc ix
        inc ix
        inc ix
        inc ix
        ld hl,swt7_left
        dec (hl)
        jp nz,.tl
        ret

; cat_dig: one decimal digit of HL -- BC = the power of ten to extract.
; A = HL div BC, HL = HL mod BC.  Repeated 16-bit subtraction (max 9
; passes per digit), used by .append's size column.
cat_dig:
        xor a
.s:     or a
        sbc hl,bc
        jr c,.d
        inc a
        jr .s
.d:     add hl,bc                   ; restore the over-subtract
        ret

swt7_tab: BLOCK 32, 0               ; the chunk's first clusters (8 x 4 B)
swt7_left: db 0                     ; entries left in the type pass
tw_prog: db "PROGRAM"               ; header type 0
tw_num:  db "NUMBERS"               ; header type 1: a numeric array
tw_str:  db "STRINGS"               ; header type 2: a character array
tw_scr:  db "SCREEN "               ; code with start 16384
tw_code: db "CODE   "               ; code at any other address
tw_corr: db "CORRUPT"               ; unknown type / unparseable header


; ---------------------------------------------------------------------------
; swt8_main: fn 13 (LOAD_BAS) -- the load engine as a module entry.  The
; body below keeps its page-16 register/code shape byte-exact; the wrapper
; maps its A-Code verdict onto the module contract: A = 0 -> CF = 0 with
; k_ret = 0 (BC; k_modrun's .done sets k_err), A != 0 -> CF = 1 for the
; .wtfail path ($FF00|code, exactly the old k_sys_load branch).
; ---------------------------------------------------------------------------
swt8_main:
        call k_load_engine          ; A = error code, 0 = ok
        or a
        jr z,.ok
        scf
        ret
.ok:    xor a
        ld (k_ret),a
        ld (k_ret+1),a
        ret

; ---- SPI / SD driver (ports $EB data, $E7 CS; bit n low = card n) ---------
; TRANSPLANTED BYTE-EXACT from fc37b45 (BCDE arg convention) on 2026-11-20:
; that exact driver just read card 0's full BPB + root directory on real
; hardware (screenshot 192333) while every later rework read zeros after the
; first sector -- so its instructions are now the ground truth.  The ONLY
; changes on top of fc37b45: (1) k_sdcs defaults to $FE (card 0), (2) the
; 31DE/31DF CRC + probe-first init rework (see sd_cmd/sd_init).  Do not
; "clean up" the register convention without a hardware test.
sd_xchg:                            ; A in = byte out, A out = byte in
        out ($EB),a
        in a,($EB)
        ret

; sd_cmd: A = cmd, BCDE = arg32 (B = MSB), H = CRC byte.  Returns A =
; response, CF=1 timeout.  H: SPI disables the CRC on every command
; EXCEPT CMD0 ($95) and CMD8 ($87 with the $1AA arg) -- 291708 proved a
; 32GB clone rejects a $FF-CRC CMD8 and demotes itself to v1/SDSC byte
; addressing (probe C: "LBA 4" served the MBR; the flip re-read's byte
; 1048576, the first address past its emulation window, = R1 $40)
; while the boot ROM, whose init sends the correct CRCs, reads that
; same card every boot.  The response-wait counter lives in BC (the
; arg bytes are dead once sent) so H survives sd_cmd and only needs
; writing where it changes.
sd_cmd:
        or $40
        call sd_xchg
        ld a,b
        call sd_xchg
        ld a,c
        call sd_xchg
        ld a,d
        call sd_xchg
        ld a,e
        call sd_xchg
        ld a,h
        call sd_xchg
        ld bc,2000
.rp:    ld a,$FF
        call sd_xchg
        cp $FF
        jr nz,.got
        dec bc
        ld a,b
        or c
        jr nz,.rp
        scf
        ret
.got:   or a
        ret

; sd_init: CF=1 on failure (no card / timeout).  Sets k_sdhc.
; Selects the card via k_sdcs (default $FE = card 0, the built-in slot;
; $FD = card 1, the ROM card -- port $E7 bit n low = card n).
sd_init:
        ld a,(k_sdcs)
        or a
        jr nz,.hcs
        ld a,$FE                    ; default: built-in card 0
        ld (k_sdcs),a
.hcs:   ld a,$FF
        out ($E7),a                 ; deselect all
        ld b,10
.clk:   ld a,$FF
        call sd_xchg                 ; 10 idle clocks with CS high
        djnz .clk
        ld a,(k_sdcs)
        out ($E7),a                 ; CS low on the selected card
        ; 31DF FAST PATH: READ_OCR with NO CMD0. The machine's power-up
        ; (the FPGA/ROM SD boot) leaves every card initialised, in SPI
        ; mode and CRC-off -- and a CMD0 reset DEMOTES quirky cards out
        ; of the negotiated state: after our full re-init the 32GB clone
        ; answered every CMD17 with sector (arg>>9) = v1/SDSC byte
        ; addressing and refused byte 1048576 with R1 $40, while the
        ; NextMMC ROM -- whose Z80 driver NEVER inits (CMD17/24/12/13
        ; only; verified by romscan_lda) and reads the same card on the
        ; same slot with block CMD17s -- works.  BCDE is garbage here:
        ; CMD58's argument is stuff bits and so is H as the CRC with
        ; SPI CRC disabled.  A mid-stream desync could false-positive a
        ; $00 R1, but this driver always finishes or CS-highs before a
        ; data phase, so no path leaves a card streaming; the warm read
        ; below still guards with CF=1.
        ld a,58
        call sd_cmd
        or a
        jr z,.pocr                  ; ready: the OCR stream follows R1
        ld b,4                      ; idle ($01) or silent ($FF): the
.fskip: ld a,$FF                    ; idle card queued 4 OCR bytes (the
        call sd_xchg                ; R3 tail) -- consume them so the
        djnz .fskip                 ; CMD0 bytes do not clock out into
                                    ; the pending response
        ld h,$95                    ; CMD0 checks its CRC even in SPI mode
        xor a                       ; CMD0
        ld b,a
        ld c,a
        ld d,a
        ld e,a
        call sd_cmd
        cp $01                      ; CMD0's answer here: $FF = the card
        jr nz,.fail                 ; never answered the select at all;
                                    ; $05 = answered but rejects the
                                    ; CMD55/ACMD41 init path
        ld a,8                      ; CMD8 (v2.0 check only -- the addressing
        ld b,0                      ; mode is decided by the CCS bit of the
        ld c,0                      ; ACMD41 OCR below, NOT by CMD8: a v2 SDSC
        ld de,$01AA                 ; card accepts CMD8 but is byte-addressed)
        ld h,$87                    ; arg $1AA's CRC: CMD8, like CMD0, checks
        call sd_cmd                 ; its CRC in SPI mode; a rejected CMD8
                                    ; demotes a card to v1/SDSC byte addressing
        ld b,4                      ; skip CMD8's 4 extra response bytes
.r8:    ld a,$FF
        call sd_xchg
        djnz .r8
        ld h,$FF                    ; back to the SPI default CRC for CMD55/
                                    ; ACMD41/CMD58 (H survives sd_cmd now)
        xor a
        ld (k_sdhc),a               ; default SDSC; CCS read below via CMD58
.acmd:  ld c,200                    ; CMD55 + ACMD41 until ready (byte-exact
.acl:   push bc                     ; the loop that worked on hardware --
        ld a,55                     ; do NOT clock extra response bytes here)
        ld b,0
        ld c,0
        ld d,0
        ld e,0
        call sd_cmd
        ld a,41
        ld b,$40
        ld c,0
        ld d,0
        ld e,0
        call sd_cmd
        pop bc
        or a
        jr z,.ready
        dec c
        jr nz,.acl
        jr .fail
.ready: ; CCS (OCR bit 30) via CMD58 READ_OCR: R3 = R1 + 4 OCR bytes.
        ; 1 = SDHC (block addressing), 0 = SDSC (byte addressing, LBA<<9).
        ld a,58                     ; the argument is stuff bits -- BCDE
        call sd_cmd                 ; stays as the ACMD41 leftovers
.pocr:  ld a,$FF
        call sd_xchg                 ; OCR byte 0 (bits 31-24)
        and $40                     ; CCS = bit 30
        jr z,.sdsc
        ld a,1
        jr .sc
.sdsc:  xor a
.sc:    ld (k_sdhc),a
        ld b,3                      ; remaining 3 OCR bytes
.ocr:   ld a,$FF
        call sd_xchg
        djnz .ocr
        ld a,$FF                    ; trailing clock with CS still low,
        call sd_xchg                 ; then CS high: the fc37b45 order,
        ld a,$FF                    ; proven working on this hardware
        out ($E7),a                 ; (0c7588b's reverse broke read #2+)
        call sd_warmk               ; 31DD: warm-up read of LBA 0, so every
        ret                         ; caller reads warm data; a warm-read
                                    ; failure propagates as CF=1 (the
                                    ; caller would have failed at its own
                                    ; first read anyway)
.fail:  scf
        ld a,$FF
        out ($E7),a
        ret

; sd_read: BCDE = 32-bit LBA (B = MSB) -> 512 bytes into k_secbuf, CF=1 err
; (31DG: the k_sdr1/k_sdstat diagnostic stores are gone with the hunt
; probes; CF alone carries the failure to the caller)
sd_read:
        ld a,$FF
        out ($E7),a                 ; CS high
        ld b,8                      ; 8 idle clocks before the command
.idle:  ld a,$FF                    ; (sd_xchg touches A only, so the old
        call sd_xchg                ; push/pop-bc padding was dead weight)
        djnz .idle
        ld a,(k_sdcs)
        out ($E7),a                 ; CS low: start of transaction
        ld a,(k_sdhc)
        or a
        jr nz,.hc
        ld a,9                      ; SDSC: byte address = LBA << 9
.shl:   push af
        or a
        rl e
        rl d
        rl c
        rl b
        pop af
        dec a
        jr nz,.shl
.hc:    ld h,$FF                    ; CMD17: the SPI default CRC
        ld a,$51                    ; CMD17
        call sd_cmd
        or a
        jr nz,.err1
        ld hl,40000                 ; wait for data token $FE
.tk:    push hl
        ld a,$FF
        call sd_xchg
        pop hl
        cp $FE
        jr z,.data
        dec hl
        ld a,h
        or l
        jr nz,.tk
        jr .err2
.data:  ld hl,k_secbuf
        ld bc,512                   ; 512 data bytes (the card trails 2
.rd:    push bc                     ; CRC bytes -- consumed below but
        push hl                     ; NEVER stored: the transplanted
        ld a,$FF                    ; fc37b45 driver stored 514, and with
        call sd_xchg                ; this layout the extra 2 bytes
        pop hl                      ; landed on k_spc/k_fattype.  Every
        ld (hl),a                   ; sector read corrupted spc with a
        inc hl                      ; junk CRC byte, CAT stayed immune
        pop bc                      ; (spc cancels out of the root
        dec bc                      ; address) but LOAD's file address
        ld a,b                      ; datastart+(clu-2)*spc pointed at a
        or c                        ; wildly wrong sector)
        jr nz,.rd
        ld a,$FF                    ; consume the 2 CRC-end bytes
        call sd_xchg
        ld a,$FF
        call sd_xchg
        ld a,$FF                    ; trailing clock with CS still low,
        call sd_xchg                 ; then CS high: the fc37b45 order,
        ld a,$FF                    ; proven working on this hardware
        out ($E7),a                 ; (0c7588b's reverse broke read #2+)
        or a
        ret
.err1:  jr .err
.err2:                              ; no $FE data token within the timeout
.err:   scf
        ld a,$FF
        call sd_xchg
        ld a,$FF
        out ($E7),a
        ret

; sd_read_ksec: read sector k_csec (4 bytes LE) into k_secbuf.
; THE CHOKE POINT: every dir/FAT reader goes through here (dir_scan,
; fat_find/k_scan_dir_sec, k_cat_sec, fat_alloc, fat_get_entry, the
; engine), so a fix at this one label covers them all.  31IT: the
; 31IF-31IH double / agreeing read is RETIRED -- its card-1
; transformed-transaction hypothesis died in the hunt (the 111012
; all-zero dir and the duplicate NXTCODE.TAP were downstream of the
; CAT-space residue bug, not the card).  One read, CF propagates.
sd_read_ksec:
        ld hl,k_csec
        ld e,(hl)
        inc hl
        ld d,(hl)
        inc hl
        ld c,(hl)
        inc hl
        ld b,(hl)
        jp sd_read

; sd_warmk: warm-up read of LBA 0 through k_csec, preserving the caller's
; k_csec and CF (sd_read_ksec's error propagates).  Fresh-init FIRST
; reads can return transformed data on real cards ("13 00 00 00 00" ->
; "14 00 01 FF 01 FF"); making the target a read #2+ brings back the true
; bytes.  31DD: called from sd_init's success tail, so EVERY operational
; path (CAT/CATL/LOAD engine/x=19 dump/x=18 peek/x=26 scanner/child spawn
; loads) warms up automatically -- previously only the debug probes did,
; and the LOAD keyword on a freshly-mounted card died with ERR_IO when
; fat_init's BPB read came back transformed (review-drive1-sd.md F1).
sd_warmk:
        ld hl,(k_csec)
        push hl
        ld hl,(k_csec+2)
        push hl
        ld hl,0
        ld (k_csec),hl
        ld (k_csec+2),hl
        call sd_read_ksec
        pop hl
        ld (k_csec+2),hl
        pop hl
        ld (k_csec),hl
        ret

; ---- FAT16/32 read-only ----------------------------------------------------
; fat_init: parse BPB (sector 0).  CF=1 on error.
; Also self-heals the addressing mode: if the partition-BPB read does
; not contain a plausible BPB (bytes/sector $0200 at +$0B), k_sdhc is
; flipped and the sector re-read -- the OCR CCS bit is a lie on some
; clone cards (the k_bps_ok retry inside the .mbr path).
fat_init:
        ld hl,0
        ld (k_part),hl
        ld (k_part+2),hl
        ld bc,0
        ld de,0
        call sd_read
        jp c,.err
        ld ix,k_secbuf
        ; sector 0 may be an MBR (partitioned card) instead of a BPB:
        ; a BPB has bytes/sector = 512 at $0B.  Otherwise take the first
        ; partition entry ($1BE: type +4, LBA start +8) and re-read the
        ; BPB from there.
        ld a,(ix+$0B)
        or a
        jr nz,.mbr
        ld a,(ix+$0C)
        cp $02
        jr nz,.mbr
        jr .bpb
.mbr:   ld ix,k_secbuf+$1BE
        ld a,(ix+4)
        or a
        jp z,.err                   ; empty partition table
        ld a,(ix+8)
        ld (k_part),a
        ld a,(ix+9)
        ld (k_part+1),a
        ld a,(ix+10)
        ld (k_part+2),a
        ld a,(ix+11)
        ld (k_part+3),a
        ld hl,k_part
        ld e,(hl)
        inc hl
        ld d,(hl)
        inc hl
        ld c,(hl)
        inc hl
        ld b,(hl)
        push bc                      ; save the partition LBA across the
        push de                      ; read (sd_read clobbers BCDE)
        call sd_read                ; BPB at the partition base
        pop de
        pop bc
        jp c,.err
        ld ix,k_secbuf
        call k_bps_ok
        jr z,.bpb
        ; Some clone cards report CCS=1 (block addressing) in the OCR but
        ; actually take byte addresses (LBA<<9): every LBA after 0 then
        ; reads the wrong, unwritten sector.  The OCR bit cannot be
        ; trusted -- validate the BPB content instead: a real BPB sector
        ; has bytes/sector = $0200 at offset $0B.  If the first read
        ; failed that check, flip the addressing mode and re-read.
        ld a,(k_sdhc)
        xor 1
        ld (k_sdhc),a
        push bc
        push de
        call sd_read
        pop de
        pop bc
        jp c,.err
        ld ix,k_secbuf
        call k_bps_ok
        jp nz,.err                   ; neither mode yields a real BPB
.bpb:   ld a,(ix+13)
        ld (k_spc),a
        ld a,(ix+16)
        ld (k_nfats),a
        ld a,(ix+17)
        ld (k_rootent),a
        ld a,(ix+18)
        ld (k_rootent+1),a
        ; k_fatstart = k_part + reserved sectors
        ld a,(ix+14)
        ld e,a
        ld a,(ix+15)
        ld d,a
        ld hl,(k_part)
        add hl,de
        ld (k_fatstart),hl
        ld hl,(k_part+2)
        ld de,0
        adc hl,de
        ld (k_fatstart+2),hl
        ld a,(ix+22)
        ld (k_fatsz),a
        ld a,(ix+23)
        ld (k_fatsz+1),a
        ld a,(k_rootent)
        ld h,a
        ld a,(k_rootent+1)
        or h
        jr nz,.f16
        ; FAT32: fatsz = dword @36, root cluster = dword @44
        ld a,(ix+36)
        ld (k_fatsz),a
        ld a,(ix+37)
        ld (k_fatsz+1),a
        ld a,(ix+38)
        ld (k_fatsz+2),a
        ld a,(ix+39)
        ld (k_fatsz+3),a
        ld a,(ix+44)
        ld (k_rootclu),a
        ld a,(ix+45)
        ld (k_rootclu+1),a
        ld a,(ix+46)
        ld (k_rootclu+2),a
        ld a,(ix+47)
        ld (k_rootclu+3),a
        ; 31HC: the FSInfo sector (BPB dword @48, usually 1) -- the
        ; FAT32 free-cluster count lives at FSInfo+488; phase 3 keeps
        ; it in step with allocations.  k_fsinfo = partition base + it.
        ld a,(ix+48)
        ld e,a
        ld a,(ix+49)
        ld d,a
        ld hl,(k_part)
        add hl,de
        ld (k_fsinfo),hl
        ld hl,(k_part+2)
        ld de,0                     ; 31HD fix: high word = k_part+2 plus
        adc hl,de                   ; the carry ONLY (the old code added
        ld (k_fsinfo+2),hl          ; the BPB word at offset 50 -- BkBootSec,
                                    ; usually 6 -- landing every FSInfo
                                    ; access ~6*64K sectors off)
        ld a,32
        ld (k_fattype),a
        jr .dstart
.f16:   ld a,16
        ld (k_fattype),a
        xor a
        ld (k_fatsz+2),a
        ld (k_fatsz+3),a
        ld (k_rootclu),a
        ld (k_rootclu+1),a
        ld (k_rootclu+2),a
        ld (k_rootclu+3),a
        ld (k_fsinfo),a
        ld (k_fsinfo+1),a
        ld (k_fsinfo+2),a
        ld (k_fsinfo+3),a
.dstart: ; k_r32 = k_fatsz * k_nfats ; k_datastart = k_fatstart + k_r32
        ld hl,(k_fatsz)
        ld (k_t32),hl
        ld hl,(k_fatsz+2)
        ld (k_t32+2),hl
        ld hl,0
        ld (k_r32),hl
        ld (k_r32+2),hl
        ld a,(k_nfats)
        ld b,a
.m1:    push bc
        ld hl,(k_r32)
        ld de,(k_t32)
        add hl,de
        ld (k_r32),hl
        ld hl,(k_r32+2)
        ld de,(k_t32+2)
        adc hl,de
        ld (k_r32+2),hl
        pop bc
        djnz .m1
        ld hl,(k_fatstart)
        ld de,(k_r32)
        add hl,de
        ld (k_datastart),hl
        ld hl,(k_fatstart+2)
        ld de,(k_r32+2)
        adc hl,de
        ld (k_datastart+2),hl
        ld a,(k_fattype)
        cp 16
        jr z,.addroot
        xor a
        ld (k_rootdir),a
        ld (k_rootdir+1),a
        ld (k_rootdir+2),a
        ld (k_rootdir+3),a
        jr .ok
.addroot: ; FAT16 fixed root dir: rootdir = datastart; datastart += rootent/16
        ld hl,(k_datastart)
        ld (k_rootdir),hl
        ld hl,(k_datastart+2)
        ld (k_rootdir+2),hl
        ld a,(k_rootent)
        ld l,a
        ld a,(k_rootent+1)
        ld h,a
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        ld de,(k_datastart)
        add hl,de
        ld (k_datastart),hl
        ld hl,(k_datastart+2)
        ld de,0
        adc hl,de
        ld (k_datastart+2),hl
.ok:
        ; 1e MODE VALIDATION (the mount lottery, 061241 witness: reads of
        ; root LBA 608 delivered a stable wrong sector while sector 0 and
        ; cat1 read true in the same run -- and sdstat 128/131 flickered
        ; across inits on the same card, 111048). The OCR CCS bit is a
        ; coin flip on clone cards, and the k_bps_ok self-heal above can
        ; never fire for it: it validates with the partition-base read,
        ; and LBA 0 is mode-INSENSITIVE (0<<9 = 0). A wrong k_sdhc shifts
        ; every sector >= 1 deterministically (SDSC mount of an SDHC card
        ; reads/writes the card's LBA<<9, and vice versa), so even the
        ; agreeing read false-passes it -- the wrong sector's content is
        ; stable and the sums agree. Validate with a mode-SENSITIVE
        ; sector: the first FAT sector, whose opening bytes are the
        ; universal FAT12/16/32 signature [media, $FF, $FF]. Signature
        ; miss -> flip k_sdhc once, re-read; still no signature -> fail
        ; the mount loudly (restore the original mode first: raw x=21
        ; runs without fat_init and would inherit the flip).
        ld hl,(k_fatstart)
        ld (k_csec),hl
        ld hl,(k_fatstart+2)
        ld (k_csec+2),hl
        call sd_read_ksec
        jr nc,.mv1
        jr .mvf                    ; read error: flip once, retry
.mv1:   call k_fat_sig
        jr z,.mvok
.mvf:   ld a,(k_sdhc)
        xor 1
        ld (k_sdhc),a
        call sd_read_ksec
        jr c,.mvbad
        call k_fat_sig
        jr z,.mvok
.mvbad: ld a,(k_sdhc)             ; neither mode validates: undo the flip
        xor 1
        ld (k_sdhc),a
        scf
        ret
.mvok:  or a
        ret
.err:   scf
        ret

; k_fat_sig: Z if k_secbuf[1..2] = $FF $FF -- the universal FAT opening
; signature after the media byte ([media, $FF, $FF, $0F/$FF]).  The
; mode-lottery validation probe above; false-positive odds ~1/64K.
k_fat_sig:
        ld a,(k_secbuf+1)
        inc a
        ret nz
        ld a,(k_secbuf+2)
        inc a
        ret

; k_bps_ok: IX = sector buffer to validate; Z (NZ) if the bytes/sector
; field at offset $0B is ($0200) -- the fingerprint of a real BPB sector.
k_bps_ok:
        ld a,(ix+11)
        or a
        ret nz
        ld a,(ix+12)
        cp 2
        ret

; k_scan_dir_sec: read k_csec, scan 16 entries.  CF=0 -> match found
; (k_firstclu/k_filesize set); CF=1 -> not here / error.
k_scan_dir_sec:
        call sd_read_ksec
        jr c,.nf
        ld ix,k_secbuf
        ld b,16
.e:     ld a,(ix+0)
        or a
        jr z,.nf                    ; end of directory
        cp $E5
        jr z,.next
        ld a,(ix+11)
        cp $0F
        jr z,.next                  ; LFN entry
        push ix
        ld hl,k_name
        ld c,11
.cmp:   ld a,(ix+0)
        cp 'a'                      ; case-fold the on-disk 8.3 byte: FAT short
        jr c,.cu                    ; names are upper-case by spec, but cards
        cp $7B                      ; written by some tools hold lower-case bytes
        jr nc,.cu
        sub $20
.cu:    cp (hl)
        jr nz,.nomatch
        inc ix
        inc hl
        dec c
        jr nz,.cmp
        pop ix
        ; first cluster.  FAT32 dirent: FstClusHI at +20/+21, FstClusLO
        ; at +26/+27 (little-endian dword).  THE OLD CODE ASSEMBLED
        ; { [26], [20], 0, 0 } -- the LO byte plus the HI byte's low
        ; half -- producing e.g. cluster 394 (0x018A) for a true
        ; 113546 (0x0001BB8A); the engine then read sector 41088
        ; instead of 1851520 and every "transformed read" diagnosis
        ; (2026-11-20 trace-experiment F) was the wrong sector's real
        ; content.  FAT16: only the 16-bit word at +26 is the cluster.
        ld a,(ix+26)
        ld (k_firstclu),a
        ld a,(ix+27)
        ld (k_firstclu+1),a
        xor a
        ld (k_firstclu+3),a          ; hi byte: 0 (clusters fit 24 bits)
        ld (k_firstclu+2),a          ; FAT16: no high half
        ld a,(k_fattype)
        cp 32
        jr nz,.fsz
        ld a,(ix+20)                 ; FAT32: FstClusHI contributes the
        ld (k_firstclu+2),a          ; third byte
.fsz:   ld a,(ix+28)
        ld (k_filesize),a
        ld a,(ix+29)
        ld (k_filesize+1),a
        ld a,(ix+30)
        ld (k_filesize+2),a
        ld a,(ix+31)
        ld (k_filesize+3),a
        or a
        ret
.nomatch:
        pop ix
.next:  ld de,32
        add ix,de
        djnz .e
.nf:    scf
        ret

; fat_find: k_name -> CF=0 + k_firstclu/k_filesize, or CF=1 not found
fat_find:
        ld a,(k_fattype)
        cp 16
        jr z,.f16
        ; FAT32: walk the root cluster chain
        ld hl,(k_rootclu)
        ld (k_cclu),hl
        ld hl,(k_rootclu+2)
        ld (k_cclu+2),hl
.ch:    call k_csec_calc
        ld a,(k_spc)
        ld b,a
.cs:    push bc
        call k_scan_dir_sec
        pop bc
        jr nc,.found
        ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        jr nz,.nc
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.nc:    djnz .cs
        call k_next_cluster
        jr c,.nf
        jr .ch
.f16:   ld hl,(k_rootdir)
        ld (k_csec),hl
        ld hl,(k_rootdir+2)
        ld (k_csec+2),hl
        ld a,(k_rootent)
        ld l,a
        ld a,(k_rootent+1)
        ld h,a
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l
        srl h
        rr l                      ; HL = root sectors = rootent/16
        ld b,h
        ld c,l
.rs:    push bc
        call k_scan_dir_sec
        pop bc
        jr nc,.found
        ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        jr nz,.nc2
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.nc2:   dec bc
        ld a,b
        or c
        jr nz,.rs
.nf:    scf
        ret
.found: or a
        ret

; k_next_cluster: advance k_cclu via the FAT.  CF=1 on end of chain.
k_next_cluster:
        ld hl,(k_cclu)             ; 31CV WITNESS: snapshot the incoming
        ld (k_filesize),hl         ; cluster WORKING value into k_filesize
                                    ; BEFORE anything rewrites cclu. The
                                    ; entry parse below OVERWRITES cclu
                                    ; with the served bytes, so the work-
                                    ; ing value was invisible at the INFO
                                    ; freeze (221915: x23 read the parsed
                                    ; zeros). 221921 then read the
                                    ; witness = 48120 CLEAN: the cclu
                                    ; cell is NOT mutated at all -- the
                                    ; boundary deaths are computation-
                                    ; side (foff carry bug 31CW; the
                                    ; t32 = 887 = 375+512 anomaly is
                                    ; exposed via INFO x27 = k_t32).
                                    ; k_filesize is unreferenced after
                                    ; fat_find (x23 was repointed here
                                    ; in 31CU).
        ld a,(k_fattype)
        cp 16
        jr z,.f16
        ; FAT32: secadd = clu>>7, foff = (clu & 127)*4
        ; 31CW FIX: the old `add a,a; add a,a; ld (k_foff+1),0` lost the
        ; OVERFLOW of (clu&127)*4 -- anything past 255 wrapped in the
        ; 8-bit A and the carry fell on the floor, so every cluster
        ; with (clu&127) >= 64 read its chain entry at WRONG OFFSET
        ; (BIGFIL's 48120: (120)*4 = 480 = 0x1E0 -> foff cell 0x00E0 =
        ; 224). The pair add's carry now builds the high byte.
        ld a,(k_cclu)
        and 127
        add a,a
        add a,a
        ld (k_foff),a
        ld a,0
        adc a,0
        ld (k_foff+1),a
        ld hl,(k_cclu)
        ld (k_t32),hl
        ld hl,(k_cclu+2)
        ld (k_t32+2),hl
        ld b,7
.s32:   or a
        ld a,(k_t32+3)
        rra
        ld (k_t32+3),a
        ld a,(k_t32+2)
        rra
        ld (k_t32+2),a
        ld a,(k_t32+1)
        rra
        ld (k_t32+1),a
        ld a,(k_t32)
        rra
        ld (k_t32),a
        djnz .s32
        jr .common
.f16:   ; secadd = clu>>8, foff = (clu & 255)*2
        ; 31DD FIX -- the FAT16 twin of the 31CW carry bug: foff is a
        ; NINE-bit value (up to 510); the high bit is the CARRY of
        ; clu_lo*2 (bit 7 of clu_lo), not bit 0 of clu_hi.  The old
        ; "ld a,(k_cclu+1); and 1" took the wrong bit and the raw
        ; "add a,a" dropped the carry, so every cluster >= 128 read its
        ; chain link at a wrong offset within the FAT sector.
        ld a,(k_cclu)
        add a,a
        ld (k_foff),a
        ld a,0
        adc a,0
        ld (k_foff+1),a
        ld a,(k_cclu+1)
        ld (k_t32),a
        xor a
        ld (k_t32+1),a
        ld (k_t32+2),a
        ld (k_t32+3),a
.common: ; k_csec = k_fatstart + k_t32
        ld hl,(k_fatstart)
        ld de,(k_t32)
        add hl,de
        ld (k_csec),hl
        ld hl,(k_fatstart+2)
        ld de,(k_t32+2)
        adc hl,de
        ld (k_csec+2),hl
        call sd_read_ksec
        jp c,.err
        ; 31JG: agree-and-retry on this FAT read. The chain hop is the
        ; one read NOT covered by dir_scan's 31JE agreeing read, and
        ; the 111624 witnesses proved it flaky in the class this
        ; hardware is known for: the heal and verify walks died at
        ; the end of root cluster 2 (k_csec 608, the stale view's
        ; death sector "NXTC") because this read served a stale EOC
        ; for FAT[2], while mode-0's hop through the same entry
        ; served the true link 3 and dir_make's entry landed live at
        ; sector 609 (the daemon's ls lists all of it: the root is a
        ; genuine two-cluster chain 2->3). Stash the 4 entry bytes,
        ; re-read, compare; on mismatch take one more read and use
        ; it -- the transformed-read class clears with later reads
        ; (31JE). k_t32 is dead here: k_csec is already computed.
.agy:   ld a,(k_foff)
        ld e,a
        ld a,(k_foff+1)
        ld d,a
        ld hl,k_secbuf
        add hl,de
        ld a,(hl)
        ld (k_t32),a
        inc hl
        ld a,(hl)
        ld (k_t32+1),a
        inc hl
        ld a,(hl)
        ld (k_t32+2),a
        inc hl
        ld a,(hl)
        ld (k_t32+3),a
        call sd_read_ksec
        jp c,.err
        ld a,(k_foff)
        ld e,a
        ld a,(k_foff+1)
        ld d,a
        ld hl,k_secbuf
        add hl,de
        ld a,(hl)
        cp (k_t32)
        jr nz,.ag3
        inc hl
        ld a,(hl)
        cp (k_t32+1)
        jr nz,.ag3
        inc hl
        ld a,(hl)
        cp (k_t32+2)
        jr nz,.ag3
        inc hl
        ld a,(hl)
        cp (k_t32+3)
        jr nz,.ag3
        jr .extr
.ag3:   call sd_read_ksec
        jp c,.err
.extr:  ld hl,k_secbuf
        ld a,(k_foff)
        ld e,a
        ld a,(k_foff+1)
        ld d,a
        add hl,de
        ld a,(k_fattype)
        cp 16
        jr z,.e16
        ld a,(hl)
        ld (k_cclu),a
        inc hl
        ld a,(hl)
        ld (k_cclu+1),a
        inc hl
        ld a,(hl)
        and $0F
        ld (k_cclu+2),a
        inc hl
        ld a,(hl)
        ld (k_cclu+3),a
        ld a,(k_cclu+3)
        or a
        jr nz,.eoc              ; MSB set: EOC marker ($FFFFFFF8+) or
                                ; reserved bits -- reject the link.  With
        ; MSB 0 the value is < $1000000 and thus a VALID cluster number:
        ; the old test demanded masked byte 2 == $0F (rejecting every
        ; normal small cluster as end-of-chain).
        ld a,(k_cclu+2)
        or a
        jr nz,.ok
        ld a,(k_cclu+1)
        or a
        jr nz,.ok
        ld a,(k_cclu)
        cp 2
        jr nc,.ok               ; 0/1: free/reserved, not a chain link
        jr .eoc
.e16:   ld a,(hl)
        ld (k_cclu),a
        inc hl
        ld a,(hl)
        ld (k_cclu+1),a
        xor a
        ld (k_cclu+2),a
        ld (k_cclu+3),a
        ld a,(k_cclu+1)
        cp $FF
        jr c,.ok
        ld a,(k_cclu)
        cp $F8
        jr nc,.eoc
.ok:    or a
        ret
.eoc:
.err:   scf
        ret

; k_csec_calc: k_csec = k_datastart + (k_cclu-2)*k_spc  (32-bit)
k_csec_calc:
        ld hl,(k_cclu)
        ld (k_t32),hl
        ld hl,(k_cclu+2)
        ld (k_t32+2),hl
        ; 32-bit (k_t32) -= 2 with proper borrow propagation (the old
        ; dec/"or h,l" test fired when the low word hit $0000, not on a
        ; borrow -- clu 2 became $FFFFFFFE and the read failed)
        ld hl,(k_t32)
        ld de,2
        or a
        sbc hl,de
        ld (k_t32),hl
        ld hl,(k_t32+2)
        ld de,0
        sbc hl,de
        ld (k_t32+2),hl
.m:     ld hl,0
        ld (k_r32),hl
        ld (k_r32+2),hl
        ld a,(k_spc)
        ld b,a
.mul:   push bc
        ld hl,(k_r32)
        ld de,(k_t32)
        add hl,de
        ld (k_r32),hl
        ld hl,(k_r32+2)
        ld de,(k_t32+2)
        adc hl,de
        ld (k_r32+2),hl
        pop bc
        djnz .mul
        ld hl,(k_datastart)
        ld de,(k_r32)
        add hl,de
        ld (k_csec),hl
        ld hl,(k_datastart+2)
        ld de,(k_r32+2)
        adc hl,de
        ld (k_csec+2),hl
        ret

; k_getw: next two file bytes as a 16-bit LE word into HL, CF on error
; (2026-11-20, five builds of STAGE=5 evidence resolved: k_getc RETURNS
; WITH HL = THE DEREF ADDRESS, lo(k_secbuf)+coff -- the second call here
; destroyed the L loaded from the first byte, so W always came back as
; 00 lo(k_secbuf)+1 with the buffer itself true.  byte0 is now protected
; across the second call.  Related: k_getc clobbers DE, and the engine's
; stage-5 word check was moved AHEAD of the getw call.)
k_getw:
        push bc
        call k_getc
        IFDEF NMT_TRACE
        ld (k_w0s),a              ; byte0's returned value and the exact
        ld (k_w0h),hl             ; HL getc dereferenced for it
        ENDIF
        push af                   ; byte0 -- getc returns HL = the deref
        call k_getc               ; address and would overwrite the L
        IFDEF NMT_TRACE
        ld (k_w1s),a              ; same pair for byte1 (the H of W)
        ld (k_w1h),hl
        ENDIF
        ld h,a
        pop af
        ld l,a
        pop bc                       ; (the `ld a,h` byte-contract exit
        or a                         ; removed 2026-11-22: both callers
        ret                          ; use HL only; the byte paid for the
                                    ; .rdsec corruption fix. 31CM: the
                                    ; jp c/.err carry plumbing removed --
                                    ; k_getc returns CF=0 on BOTH paths
                                    ; (normal `or a`, the .x leg of
                                    ; cp 2's carry-clear; see the 31CK
                                    ; .str note), freeing the 13 bytes
                                    ; that fund the entry-veto decay wait)

; k_getc: next byte of the file into A (sequential reader over k_secbuf)
; 31CC: THE REGISTER-MARKER REDESIGN. The 31CA/31CB probes settled the
; far blackout's shape: within ONE call, the head r-store lands (r=193
; = every call counted), the post-call reset lands, but ANY store
; between the .x branch and the call's return dies -- and the 31CB
; bank scan (x=31 over banks 0-255 after a genuine far failure) found
; the $AA sentinel in NO bank: the window's stores never reach RAM
; under any mapping. They are truly lost. Registers, however, cross
; the window (the delivered F[511] byte is stream-proven), and the
; .str-loop context lands in far (put_tgt's payload demonstrably
; reaches the child's pages). So the refill moves OUT of the doomed
; window entirely: the crossing delivers old F[511] and returns E=1
; as the crossing marker; NOTHING is called or stored from .x; the
; .str loop consumes E and does the coff reset + k_nextsec refill in
; its own landing context. If the landing-class theory holds, far
; loads come alive with this one wire; if the driver context is
; blacked too, the failure signature stays stage-14-shaped and the
; next probe aims at the loop context. Near stream is byte-identical
; (the refill happens at the marker consumption, before the F[0]
; read of the next sector -- same order, one call later).
; Non-.str getc callers cannot see crossings (stages 5-6-10-11 read
; < 512 bytes of the pre-read first sector); the stage-14 parity getc
; may cross on 512-aligned files -- its flag residue ($5B32) is
; cleared by the engine's stage-4 sanitize before the next load's
; payload loop (31CK; E itself no longer needs sanitizing -- the
; .str head reads the flag cell, not E).
k_getc:
        ld hl,$5B30                ; 31B9 per-call witness kept: a far
        inc (hl)                   ; load executes the entry 6593x (193
        ld hl,(k_coff)            ; mod 256); plate cell PEEK 23344
        inc hl                    ; w = v+1, at most 512 in-register
        ld a,h                    ; crossing test BEFORE anything touches
        cp 2                      ; hl further (the 31C7 b-park variant
        jr nc,.x                  ; deref-corrupted hl and stored the
        ld (k_coff),hl            ; ADDRESS -- 22144?-era "can't load"
        ld de,k_secbuf-1          ; NORMAL: store w first (<= 511), then
        add hl,de                 ; fold the deref: hl = k_secbuf+v
        ld a,(hl)                 ; the byte of the CURRENT sector
        ld e,0                    ; E = 0: the crossing marker off
        or a
        ret
.x:     ld a,(k_secbuf+511)        ; CROSSING (w == 512): the old F[511],
        ld e,1                    ; then ONLY the register marker -- no
        ret                       ; store, no call, no error path: the
                                  ; .str loop's E consume owns the reset
                                  ; and the refill now. Carry is still
                                  ; clear from the cp 2 above.

; k_nextsec: advance to the next sector of the file (cluster chain aware)
; 31B7: entry counted on the CALLER'S PLATE ($5B2F = PEEK 23343),
; like k_getc's reset counter at $5B30 -- the 31B5/31B6 kernel-page
; witnesses (k_nsec/k_nres/k_wsec) all proved the far-load crossing
; writes vanish from page 16 while the delivery works; plate writes
; land in the parent's own page 11, PEEKable without any syscall.
k_nextsec:
        ld hl,$5B2F               ; 31B7 entry counter kept (PEEK 23343),
        inc (hl)                  ; 31C7: inc (hl) form (was 7 bytes; the
                                  ; byte form's 3 freed bytes fund the
                                  ; inline NEXTREG read in k_getc)
        ld a,(k_csinclu)
        inc a
        ld (k_csinclu),a
        ld b,a
        ld a,(k_spc)
        cp b
        jr nz,.same
        call k_next_cluster
        jr c,.err
        xor a
        ld (k_csinclu),a
        call k_csec_calc
        jr .rd
.same:  ld hl,(k_csec)
        inc hl
        ld (k_csec),hl
        ld a,h
        or l
        jr nz,.rd
        ld hl,(k_csec+2)
        inc hl
        ld (k_csec+2),hl
.rd:    jp sd_read_ksec       ; 31CV: the k_wsec store dropped -- its only
                              ; reader (INFO x30) was repointed in 31CS
.err:   scf
        ret

; ---- k_load_engine: A = error code (0 = ok) --------------------------------
; Uses k_ldtgt / k_ldtype / k_ldstart / k_name.  Loads the tape-format file
; into the target: type 0 -> program area + fixups, type 1 -> CODE range.
; Progress trace in k_ldstage (INFO x=21 returns it + the reader's k_coff
; high byte): the value is the number of the check that failed --
; 1 sd_init, 2 fat_init, 3 fat_find, 4 file-first-sector pre-read,
; 5 $0013 header word, 6 19 header bytes, 7 header flag, 8 header
; parity, 9 header type, 10 data length word, 11 data flag, 12
; destination/guard, 13 payload stream, 14 data parity, 15 = success.
k_load_engine:
        ld a,1                      ; stage trace, readable via INFO x=21:
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF             ; N = the check that failed
        call sd_init
        jp c,.io
        ld a,2
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        call fat_init
        jp c,.io
        ld a,3
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        call fat_find
        jp c,.nf
        ; init sequential reader at first cluster: pre-read the first
        ; sector into k_secbuf.  k_nextsec ADVANCES before it reads, so
        ; the old coff=512 seed made the first getc read the file's
        ; SECOND sector -- the first getw saw offset 512 instead of the
        ; $0013 header-block word and everything died with ERR_IO
        ld hl,(k_firstclu)
        ld (k_cclu),hl
        ld hl,(k_firstclu+2)
        ld (k_cclu+2),hl
        call k_csec_calc
        ; (X-1 run-in removed; the "transformed read" quirk is real but
        ; only fires on a data read DIRECTLY after a distant predecessor
        ; -- A/C/E/F's X reads always had an adjacent or no predecessor
        ; and always HIT; see the stage-4 double-read below.)
        ld a,4
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        call sd_read_ksec          ; warm-up: the root->data-region jump
        jp c,.io                    ; is the distant-predecessor read that
        call sd_read_ksec          ; comes back transformed on card 1
        jp c,.io                    ; (review-drive1-sd.md F1); read #2+
                                    ; serves the true bytes (the removed
                                    ; 31CW-era double-read never fired the
                                    ; trigger: its test files sat on card 0)
        xor a
        ld (k_coff),a
        ld (k_coff+1),a
        ld (k_csinclu),a
        ld ($5B32),a                ; 31CK: sanitize the crossing-flag
                                    ; cell (residue from a load that died
                                    ; at .sdone with the flag still
                                    ; armed). The 31CC-era `ld e,0`
                                    ; marker sanitize is retired: the
                                    ; .str head no longer reads E --
                                    ; stage 5 re-defines E anyway when
                                    ; it loads the length word into DE.
        ; TAP: 2-byte LE length word, then the header block (19 bytes)
        ; (2026-11-20, builds 016-0221 resolved: the "garbage" W that
        ; always equaled lo(k_secbuf)+1 was k_getw itself -- the second
        ; getc call returns HL = the deref address and overwrote the L
        ; staged from byte0; the buffer, DE and B0 were true all along.
        ; The word is checked from the direct (nn) load BEFORE getw,
        ; because k_getc clobbers DE; getw still consumes the two
        ; stream bytes and now returns the true word as W.)
        ld de,(k_secbuf)           ; the length word straight from memory
        IFDEF NMT_TRACE
        ld (k_sdes),de             ; the (nn) path's answer at the same
        ld (k_tsp),sp              ; SP snapshot at the failing instant
        ENDIF
        ld a,5
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        ld a,e                      ; check DE BEFORE the getw call:
        cp 19                       ; k_getc clobbers DE (ld de,512 /
        jp nz,.io                   ; ld de,k_secbuf) -- checking after
        ld a,d                      ; the call compared the buffer's
        or a                        ; address low byte, 0C7, not the word
        jp nz,.io
        call k_getw                 ; advance the reader past the word
        ld (k_ret),hl               ; diagnostic stash: the word the reader
                                    ; actually saw (trace prints it as W=)
                                    ; (31CN: the dead `jp c,.io` removed --
                                    ; getw's tail `or a` clears carry; the
                                    ; freed bytes fund the wait sizing)
        IFDEF NMT_TRACE
        ld a,(k_secbuf)             ; discriminator (trace build only):
        ld (k_csinclu),a            ; buffer[0] at the same instant
        ENDIF
        ld a,6
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        ld hl,k_hdr
        ld b,19
.hl:    push bc
        push hl
        call k_getc
        pop hl
        pop bc
        jp c,.io
        ld (hl),a
        inc hl
        djnz .hl
        ld a,7
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        ld a,(k_hdr)
        or a
        jp nz,.io                   ; header flag must be $00
        ld a,8
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        call k_xor19
        or a
        jp nz,.io                   ; parity
        ld a,9
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        ld a,(k_ldtype)
        or a
        jr nz,.ckcode
        ld a,(k_hdr+1)
        or a
        jp nz,.io                   ; want header type 0
        jr .doload
.ckcode: ld a,(k_ldtype)
        cp 1
        jr z,.ckcod
        cp 4                        ; 1e phase C: DATA (2/3) -- the
        jp nc,.nosys                ; expected header type is 1 (numeric)
        dec a                       ; or 2 (char): k_ldtype - 1; the
        ld b,a                      ; command's letter (k_datnm) picked
        ld a,(k_hdr+1)              ; the type at load time, stock way
        cp b
        jp nz,.io
        jr .doload
.ckcod: ld a,(k_hdr+1)
        cp 3
        jp nz,.io                   ; want header type 3 (code)
.doload: ; TAP: data-block length word = payload + flag + parity
        ld a,10
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        call k_getw                 ; (31CN: dead `jp c,.io` removed -- the
                                    ; stripped getw tail `or a` clears CF)
        ld a,(k_hdr+12)            ; 31C9: expected word = datalen+2 must
        add a,2                    ; be assembled BEFORE the compare: the
        ld e,a                     ; old cp-lo/adc-hi sequence lost the
        ld a,(k_hdr+13)            ; add's carry at cp (cp clears CF), so
        adc a,0                    ; any datalen whose lo byte is $FF
        ld d,a                     ; -- first met with FWALKQ's $0AFF+2
        or a                       ; -- read $0B01 but expected $0A01
        sbc hl,de                  ; and died flag-clean at stage 10
        jp nz,.io
        ld a,11
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        call k_getc                 ; data flag
        jp c,.io
        cp $FF
        jp nz,.io
        ; destination
        ld a,12
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        ld a,(k_ldtype)
        or a
        jp z,.cbas                   ; 31IZ: jp -- the walk block pushed the
        cp 2                         ; far branches out of jr range
        jp c,.cdest                  ; type 1 CODE keeps the old path
        ; --- DATA (1e phase C): the stock LD-DATA surgery at E_LINE-1.
        ; 31IZ: the stock SA-DATA flow's "variables data pointer" (the
        ; trampoline's HL, W_THL) proved unreliable on hardware -- it
        ; ran one entry past d, so the reclaim ate e$ and the old zeroed
        ; d entry stayed ahead of the new one (d(1)=0, deeper lookups
        ; derailed).  The engine walks the caller's chain itself for
        ; the letter k_datnm (PB_ANAME -- the dump witnesses proved the
        ; letter correct), using the k_find_fstr rules proven by the
        ; f$ lookups: bit5 clear = string/array (2-byte len + body);
        ; bit5 set: bit7+bit6 = for/next (name+18), bit7+~bit6 =
        ; long-named (name chars to the inverted last + 5), else simple
        ; numeric (name+5).  Found: the entry ([letter][len lo][len hi]
        ; at the head, size = the length word + 3) is reclaimed first.
        ; Not found: the plain append (k_ldstart = 0).  Then the new
        ; entry's room (datalen+3) is made at E_LINE-1 and the head is
        ; written at the hole; the payload lands at hole+3 via .dstr.
        ; Near target only: the trampoline forces PB_TARGET=$FF
        ld hl,(VARS_SV)
        ld a,(k_datnm)
        ld b,a
.cwlk:  ld a,(hl)
        cp $80
        jr z,.cnf                    ; chain end: the array does not exist
        cp b
        jr z,.cfnd                   ; exact letter match (type bits incl.)
        bit 5,a
        jr z,.cws
        bit 7,a
        jr nz,.cwn
        inc hl                       ; simple numeric: name + 5
        ld de,5
        add hl,de
        jr .cwlk
.cwn:   bit 6,a
        jr nz,.cwf
.cwl:   inc hl                       ; long-named: scan to the inverted char
        ld a,(hl)
        rla
        jr nc,.cwl
        inc hl
        ld de,5
        add hl,de
        jr .cwlk
.cwf:   ld de,19                     ; for/next: name + 18
        add hl,de
        jr .cwlk
.cws:   inc hl                       ; string/array: 2-byte len + body
        ld e,(hl)
        inc hl
        ld d,(hl)
        inc hl
        add hl,de
        jr .cwlk
.cnf:   ld hl,0
        ld (k_ldstart),hl
        jr .cnew
.cfnd:  ld (k_ldstart),hl           ; staged cell = the entry head
        inc hl
        ld e,(hl)
        inc hl
        ld d,(hl)                    ; DE = the entry's length word
        ld hl,3
        add hl,de                    ; HL = size = the length word + 3
        ld c,l
        ld b,h                       ; BC = size
        ld hl,(k_ldstart)            ; HL = the entry head again
        call swt_recl                ; walk the words down + slide
.cnew:  ; --- the new entry's room: datalen+3 bytes at E_LINE-1 ---
        ld a,(k_hdr+12)
        add a,3
        ld l,a
        ld a,(k_hdr+13)
        adc a,0
        ld h,a                      ; HL = datalen+3
        ld (k_ldlen),hl
        ld de,(STKEND_SV)           ; guard: the new STKEND stays below
        add hl,de                   ; $E000 (slot 7 = this page here)
        ld a,h
        cp $E0
        jp nc,.badst
        ld hl,(ELINE_SV)
        dec hl                      ; the hole bottom = E_LINE-1
        ld (k_addr),hl
        call k_mkroom               ; the move + the 14-word lift
        ld hl,(k_addr)              ; k_mkroom leaves HL at the walk's
        ld a,(k_datnm)              ; end: reload the hole bottom and
        ld (hl),a                   ; write the new entry head there:
        inc hl                      ; [letter][len lo][len hi]
        ld a,(k_hdr+12)
        ld (hl),a
        inc hl
        ld a,(k_hdr+13)
        ld (hl),a
        inc hl                      ; HL = hole+3 = the payload dest
        jr .dstr
.cbas:  call k_rd_prog              ; HL = target PROG
        jr .dstr
.cdest: ld hl,(k_ldstart)
        ld a,h                      ; 1e phase B: start 0 = the stock
        or l                        ; bare-CODE form (SA-CODE-2 stacks
        jr nz,.cdst                 ; USE-ZERO) -- load at the file's own
        ld a,(k_hdr+14)             ; saved start = the header param1
        ld l,a
        ld a,(k_hdr+15)
        ld h,a
.cdst:
.dstr:  ld (k_addr),hl
        ld (k_dst),hl               ; 31DN: the load basis.  k_addr is the
                                    ; copy CURSOR -- the .str loop bumps it
                                    ; per byte -- and k_fixup_prog ran off
                                    ; the advanced cursor, adding param2
                                    ; to a k_addr already carrying the
                                    ; whole payload: VARS = PROG + 2*body,
                                    ; the el-doubling every probe showed.
                                    ; The fixup takes the basis instead
        ; guard: type-0 dest must be a valid program area (a not-yet-booted
        ; target has PROG=0 and would scribble over the ROM window)
        ld a,(k_ldtype)
        or a
        jr nz,.nchk
        ld a,h
        cp $40
        jp c,.badst
        cp $80
        jp nc,.badst                 ; 31B3: type-0 dest spans $4000-$7FFF
.nchk:  ld a,(k_hdr+12)             ; payload length
        ld l,a
        ld a,(k_hdr+13)
        ld h,a
        ld (k_ldlen),hl
        ld bc,hl
        ; 31HW (roadmap 1d): the engine runs as a page-17 module, so
        ; slot 7 is THIS page, not the target's -- cap the write
        ; span below $E000 (dst + len).  Only a 33K+ payload can hit
        ; it, and SAVE's own $7FFF payload cap means round-trips
        ; never do
        ld de,(k_dst)
        add hl,de
        ld a,h
        cp $E0
        jp nc,.badst
        ; stock pre-move before the copy (211659): the typed LOAD line at
        ; E_LINE is live parse context -- make the payload's room at PROG
        ; so the line rides up and the pointers stay coherent.  Blitz-
        ; copying across it made the returning parser write its records
        ; into the landed program's tail.  Near target only: a far copy
        ; has no live command line to protect
        ; 31IU: TYPE-0 ONLY.  A CODE/SCREEN$ payload lands at k_ldstart
        ; ($4000 for SCREEN$), NOT at PROG -- the move would orphan a
        ; +len copy of [k_addr..STKEND] (the whole screen+sysvars+
        ; program for a SCREEN$ load) while the bumped WORKSP/STKBOT/
        ; STKEND/NXTLIN point into the orphan and PROG/E_LINE/CH_ADD
        ; keep the stale original: a split-brain BASIC state (the
        ; 31IM-era "loads the screen then freezes").  Stock tape CODE
        ; loads move nothing.
        ld a,(k_ldtype)
        or a
        jr nz,.nomv
        ld a,(k_ldtgt)
        ld b,a
        ld a,(k_cur)
        cp b
        jr nz,.nomv
        ld hl,(STKEND_SV)           ; the mkroom move's new top must
        ld de,(k_ldlen)             ; stay below $E000 too -- the live
        add hl,de                   ; line's workspace rides up to it
        ld a,h                      ; (a typed direct-command load has
        cp $E0                      ; its line near $FF50 = slot 7)
        jp nc,.badst
        call k_mkroom
        ld bc,(k_ldlen)             ; k_mkroom clobbers BC: restage count
.nomv:
        ld a,$FF                    ; data-block checksum covers the $FF
        ld (k_xor),a                ; flag byte too -- seeding with 0 left
                                     ; exactly the flag in the XOR and
                                     ; failed every load at stage 13
        ld a,13
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JU probe V2: stage 13 paints BLACK
        ld a,0                       ; (was cyan, colliding with stage 5);
        out ($FE),a                  ; standing black = the .str payload
        ENDIF                        ; loop hung (k_getc/k_put_tgt per byte)
.str:   ld a,b
        or c
        jr z,.sdone
        ld a,($5B32)              ; 31CK: the consume trigger no longer
        or a                       ; reads the E register at this head.
        jr z,.m1                   ; 221623 (31CJ) removed the put_tgt
                                   ; E-clobber and NOTHING moved: the
                                   ; far stream printed
                                   ; e1/r193/s1=1/stage14/res$69/
                                   ; csec+1/o425 -- bit-identical to
                                   ; 31CH/31CI. Combined with the stubs'
                                   ; DI (the whole syscall runs
                                   ; interrupt-off: no tick or task
                                   ; switch can touch the loop), this
                                   ; pins the marker's death to the
                                   ; linear path between the getc
                                   ; return and this head -- with no
                                   ; E-writer left in it. The channel
                                   ; that IS proven to reach this far
                                   ; is RAM (the old same-iteration
                                   ; consume fired 12 resets there:
                                   ; driver-context stores land). 31CK
                                   ; snapshots E into the flag cell
                                   ; $5B32 (the retired s2 cell, PEEK
                                   ; 23346 -- FWALKR's x-line prints
                                   ; it) at the earliest same-iteration
                                   ; position, and the head reads the
                                   ; FLAG. Self-clearing: getc
                                    ; re-defines E every call (ld e,0
                                   ; on the normal path), so every
                                   ; normal iteration stores 0 over
                                   ; the flag; stage 4 clears it once
                                   ; more for cross-load residue.
                                   ; (31CO: the 31CM/31CN decay waits
                                   ; are GONE -- they bought nothing
                                   ; twice (221657: 30ms, 221704:
                                   ; 180ms, both e0/o449 bit-identical
                                   ; to no wait) and taxed every near
                                   ; crossing 180ms; the far mode they
                                   ; were meant to rescue is removed
                                   ; with USR 1354. Near crossing
                                   ; refills never needed a wait: e=5,
                                   ; r=67 across every build.)
        IFDEF NMT_LOADPROBE          ; 31JU probe V2: red = the sector
        ld a,2                       ; refill (k_nextsec/chain hop) is
        out ($FE),a                  ; active; .bk repaints black on return
        ENDIF
        ld hl,0
        ld (k_coff),hl             ; the reset (proven landing class)
        push bc
        ld hl,.bk
        push hl
        ld hl,k_nextsec
        jp (hl)
.bk:
        IFDEF NMT_LOADPROBE          ; 31JU probe V2: refill returned --
        ld a,0                       ; back to stage-13 black (flags live:
        out ($FE),a                  ; the .errf branch below reads CF)
        ENDIF
        pop bc
        jr c,.errf
.m1:
        push bc
        call k_getc
        pop bc
        push af                     ; park the delivered byte (the capture
        ld a,e                     ; below spends A): the flag store
        ld ($5B32),a               ; sits at the same-iteration position
        pop af                      ; where the 31CC-era layout read E and
                                    ; fired 12 consumes -- the proven
                                    ; landing class. 31CK also deleted
                                    ; the dead `jr c,.io` here and at
                                    ; .sdone: k_getc returns CF=0 on
                                    ; BOTH paths (the normal leg's
                                    ; `or a`, the .x leg inheriting
                                    ; cp 2's carry-clear), so that
                                    ; branch could never fire.
        push af
        ld hl,k_xor
        xor (hl)
        ld (hl),a
        pop af
        push bc
        ld hl,(k_addr)
        call k_put_tgt
        pop bc
        ld hl,(k_addr)
        inc hl
        ld (k_addr),hl
        dec bc
        jr .str
        ; KNOWN EDGE (31CH, accepted for the experiment): a payload
        ; ending exactly on a 512 boundary leaves the marker dangling
        ; at .sdone -- the stage-14 parity getc sees coff 511, marks
        ; again and delivers a second F[511] as the parity byte, so
        ; 512-aligned files fail their parity check. No fixture is
        ; aligned; stage-4 clears the flag cell for the next load.
        ; (31CK: this `jr .str` was dead code -- the only fallthrough
        ; into this comment zone comes from the loop's own `jr .str`
        ; above -- and funded the flag-capture park in .m1.)
.sdone: ld a,14                     ; (was dead code after `jr .str`: the
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF            ; stage-14 marker was never reached
        call k_getc                 ; (the 31B8 exit marker at $5B2D was
                                   ; dropped in 31C8 -- k_ldstage 14
                                   ; carries the same information; the
                                   ; 3 bytes fund the inline NEXTREG
                                   ; $52 witness in k_getc. 31CK: the
                                   ; dead `jr c,.io` here went the same
                                   ; way -- k_getc always returns CF=0)
        ld hl,k_xor
        xor (hl)
        ld (hl),a                   ; stash the residue: zero on success,
        or a                        ; the off-pattern on a parity failure
        jr nz,.io                   ; (readable via INFO x=21's high byte)
        ld a,(k_ldtype)
        or a
        jr nz,.ok
        call k_fixup_prog
.ok:    ld a,15
        ld (k_ldstage),a
        IFDEF NMT_LOADPROBE          ; 31JT probe: border = stage & 7
        out ($FE),a
        ENDIF
        xor a
        ret
.badst: ld a,ERR_BADST
        ret
.errf:  jp .io                      ; 31CH: the pop bc at .bk already
                                    ; rebalanced the stack; plain exit
.io:    ld a,ERR_IO
        ret
.nf:    ld a,ERR_NOFILE
        ret
.nosys: ld a,ERR_NOSYS
        ret

; k_xor19: A = XOR of k_hdr[0..18]
k_xor19:
        ld hl,k_hdr
        ld b,19
        xor a
.x:     xor (hl)
        inc hl
        djnz .x
        ret

        IFNDEF NMT_TRACE
        DISPLAY "M4 module page use: ", $, " (window $E000-$FFFF)"
        ENDIF
        ASSERT $ - $E000 <= $2000   ; the module stays within page 17
        ENDIF                       ; (the TRACE variant ships no module)

; ===========================================================================
; Part 3 -- bootstrap (NEX entry bank 9: pages 18+19 at $C000-$FFFF)
; ===========================================================================
        MMU 6 7, ENTRY_BANK*2, $C000

boot:
        di                           ; loader handover state is undefined
        im 1                         ; R8
        nextreg $07, NMT_CPU_SPEED   ; R44/R45
        ; force a deterministic interrupt subsystem (R-bit M1 fix, see
        ; src/nextmt_m1.asm: NEX loaders hand over with hw-im2 latch mode
        ; in which requests re-fire on every RETI, and our resume path
        ; ends in RETI)
        nextreg $C0, 0               ; classic pulse mode maskable int
        nextreg $22, 0               ; ULA int enabled, line int disabled
        nextreg $C4, $01             ; only ULA device int
        nextreg $C5, 0               ; CTC channel ints off
        nextreg $C6, 0               ; UART ints off
        nextreg $C8, $03             ; clear pending status: ULA + line
        nextreg $C9, $FF             ; clear pending status: all CTC
        nextreg $CA, $7F             ; clear pending status: UARTs
        ; NOTE (31HY->31HZ): do NOT touch NextReg $06 here.  The 31HY
        ; build RMW-cleared bits 4/3 to kill the button NMIs -- but bit
        ; 3 is the M1/Multiface NMI, pmark's SCREENSHOT button, and
        ; clearing it broke that workflow.  Bit 4 (DRIVE/DivMMC) was
        ; already inactive in this NEX environment anyway (the button
        ; never NMI'd before 31HY), so the whole RMW is retired: the
        ; k_tick poll reads the level from reg $10 and needs no NMI
        ; cooperation at all.
        nextreg $51, PAGE_KERNEL     ; factory visible for the boot calls

        call k_alloc_init           ; seed the free pool (§4.1)
        call k_task_new             ; create task 0 (empty interpreter)
        jr c,.dead                  ; cannot happen on a healthy machine
        ; task 0 is THE visible task (§13/R35): its slot-2 entry is the
        ; display page; its private page keeps the copy while visible
        ld hl,KTCB+TCB_PAGES
        ld (hl),PAGE_DISPLAY
        ld a,1
        ld (KTCB+TCB_FLAGS),a
        ; zero the display page itself (NEX loader leftovers) and set
        ; the live visibility byte
        nextreg SCRATCH_SLOT+$50, PAGE_DISPLAY
        ld hl,SCRATCH_ADR
        xor a
        ld (hl),a
        ld de,SCRATCH_ADR+1
        ld bc,$1FFF
        ldir
        ld a,1
        ld (SCRATCH_ADR+VIS_BYTE_OFF),a

        ; ---- final map: task 0's environment (R45: task 0 runs first) --
        nextreg $50, PAGE_ROM_LO
        ld hl,KTCB+TCB_PAGES
        ld a,(hl) : inc hl : nextreg $52,a
        ld a,(hl) : inc hl : nextreg $53,a
        ld a,(hl) : inc hl : nextreg $54,a
        ld a,(hl) :           nextreg $55,a   ; replaces the scratch window

        ; ---- hand task 0 control through the common resume stub ----
        ; (as M1: slots 6/7 still map this code, so the last two writes
        ; happen from the staged tail in page 10's $5B00 area)
        ld hl,boot_tail
        ld de,$5B00
        ld bc,boot_tail_end-boot_tail
        ldir
        ld sp,Task_CTX_SP
        jp $5B00

.dead:  jr .dead                    ; freeze visibly (black border) if
                                     ; the allocator/TCB pool is broken

boot_tail:
        ld a,(KTCB+TCB_PAGES+4) : nextreg $56,a
        ld a,(KTCB+TCB_PAGES+5) : nextreg $57,a
        jp K_RESUME_ROM
boot_tail_end:

; rst9 -- the SOFT RESET wipe (USR 1885).  Entered from stub_reset with
; slot 6 = this bank ($C000), slot 1 still the ROM, interrupts off, the
; caller's registers/stack arbitrary (they are abandoned -- nothing
; returns).  Re-entering boot ALONE is not a reset: on a soft re-entry
; the TCB table still holds every live task, so k_task_new would skip
; the in-use TCB 0, the old tasks would survive with re-seeded pages,
; and the allocator's TCB cross-check could refuse the pool re-seed.
; So: wipe first (all 16 TCBs, all 16 IPC mailboxes, the scheduler
; roots), then boot re-runs the exact power-on sequence on an empty
; world -- k_alloc_init re-seeds the page pool, k_task_new births task
; 0 in the now-FREE TCB 0 (zero-filled pages, ROM cold-start context),
; the display page is zeroed, task 0's environment is mapped and
; control hands over through K_RESUME_ROM.  Runtime scratch (k_err,
; k_ret, IPC block records, spawn state) lives inside the wiped TCBs or
; is overwritten on first use; SD/FAT caches re-init lazily on the
; next CAT/LOAD, exactly as after a power-on cold start.
rst9:
        nextreg $51, PAGE_KERNEL     ; TCBs/IPC/kernel vars at $3Axx-$3FFF
        ld hl,KTCB                  ; wipe all 16 TCBs: every task dies
        ld de,KTCB+1
        ld bc,16*TCB_SIZE-1
        xor a
        ld (hl),a
        ldir
        IFNDEF NMT_TRACE
        ld hl,ipc_data               ; wipe the 16 mailboxes (data + masks)
        ld de,ipc_data+1
        ld bc,47                     ; 16 data + 32 mask bytes (31KM 4l)
        ld (hl),a
        ldir
        ENDIF                        ; TRACE: no IPC engine, no mailboxes
        ld (k_cur),a                 ; scheduler roots back to power-on
        ld (k_visible),a
        ; 2026-11-29 hardening (the 31CY blank-screen freeze): mimic the
        ; NEX loader handover before re-entering boot -- the loader
        ; leaves the entry bank mapped in BOTH slot-6 pages and
        ; SP = $FFFE (R44), while the USR stub arrives with slot 7 =
        ; the dying task's stack page and the caller's BASIC SP.
        ; boot's calls (k_alloc_init, k_task_new) then push on exactly
        ; the stack shape power-on provides.
        nextreg $57, ENTRY_BANK*2+1
        ld sp,$FFFE
        jp boot

; ===========================================================================
; Part 4 -- packaging (NEX V1.2, spec R44)
; ===========================================================================
        IFDEF NMT_TRACE
        CSPECTMAP "out/nextmt_m5.nexmap"
        SAVENEX OPEN "out/nextmt_m5.nex", boot, $FFFE, ENTRY_BANK
        ELSE
        IFDEF NMT_LOADPROBE
        CSPECTMAP "out/nextmt_m4_probe.nexmap"
        SAVENEX OPEN "out/nextmt_m4_probe.nex", boot, $FFFE, ENTRY_BANK
        ELSE
        IFDEF NMT_IPCPROBE
        CSPECTMAP "out/nextmt_m4_ipcp.nexmap"
        SAVENEX OPEN "out/nextmt_m4_ipcp.nex", boot, $FFFE, ENTRY_BANK
        ELSE
        CSPECTMAP "out/nextmt_m4.nexmap"
        SAVENEX OPEN "out/nextmt_m4.nex", boot, $FFFE, ENTRY_BANK
        ENDIF
        ENDIF
        ENDIF
        SAVENEX CORE 3, 1, 5         ; >= core 3.01.05
        SAVENEX CFG 0, 0, 0, 0       ; black border, close NEX, RAM = 768K
        SAVENEX BANK 6, 8, ENTRY_BANK ; ROM+patches, kernel, bootstrap
        SAVENEX CLOSE
