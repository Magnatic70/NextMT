#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# NextMT -- one-command build (sjasmplus) for all milestones implemented so
# far.  Each target assembles a .nex and is structurally verified:
#
#   ./build.sh [all|m0|m1|m2|m4|m5]   (default: all)
#   NMT_CPU_SPEED=... controls the bootstrap CPU speed (NEXTREG $07):
#     m0 default 3.5 MHz (ghost behaves exactly like a stock 48K)
#     m1 default 28 MHz   (OS target speed, R45)
#     values: 3.5|0, 7, 14, 28
#
# Verification per target:
#   - the source ROM file is the byte-exact original Sinclair 48K ROM
#   - NEX V1.2 header fields (R44): RAM byte = 0 (768K), core >= 3.01.05,
#     entry bank, SP/PC, bank map
#   - R4 byte-diff: the shipped ROM image differs from the original ONLY in
#     the documented patch ranges; exact patched bytes verified; report in
#     out/romdiff_<target>.txt
#   - code-signature spot checks on the kernel/bootstrap bank payloads
# ---------------------------------------------------------------------------
# M4/M5 boot banner: the v1 version zone "V1" + a 2-char base-36 build id
# (digits then uppercase letters; "00" = the v1 release itself; the id is
# CONSECUTIVE PER ROM BUILD -- pmark's decision, 2026-12-13, replacing the
# old commit-count BN/VBASE scheme whose ids jumped over docs-only commits).
# buildid.txt (repo root, checked in) holds the LAST-USED decimal id; every
# build.sh run that assembles a banner-bearing ROM (M4/M5) takes last+1 and
# writes it back IMMEDIATELY -- a failed build burns its id, which keeps ids
# unique and monotonic.  Docs-only commits no longer advance the counter.
BUILDID_FILE=buildid.txt
b36ch() { if (( $1 < 10 )); then echo $(( 48 + $1 )); else echo $(( 55 + $1 )); fi; }
take_build_id() {
    local last
    last=$(cat "$BUILDID_FILE" 2>/dev/null || echo 0)
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    BD=$(( last + 1 ))
    if (( BD > 1295 )); then
        echo "ERROR: build id $BD outside the 2-char base-36 range" >&2
        exit 1
    fi
    printf '%s\n' "$BD" > "$BUILDID_FILE"
    BD1=$(b36ch $(( (BD / 36) % 36 )))
    BD0=$(b36ch $(( BD % 36 )))
    VZONE="V1$(printf \\x$(printf %x $BD1))$(printf \\x$(printf %x $BD0))"
}
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

ROM_MD5_ORIGINAL=4c42a2f075212361c3117015b107ff68   # original Sinclair 48K ROM
ROM=rom/48.rom
ROM_SIZE=16384
HDR=512
TMPDIR_LOCAL=$(mktemp -d)
trap 'rm -rf "$TMPDIR_LOCAL"' EXIT

# --- 0) guard: ship only the untouched original 48K ROM -------------------
[[ -f "$ROM" ]] || { echo "ERROR: $ROM missing" >&2; exit 1; }
md5=$(md5sum "$ROM" | cut -d' ' -f1)
[[ "$md5" == "$ROM_MD5_ORIGINAL" ]] || {
    echo "ERROR: $ROM is not the original 48K ROM (md5 $md5)" >&2; exit 1; }

speed_imm() {   # $1 = default speed label, $2... resolved from environment
    local def=$1
    case "${NMT_CPU_SPEED:-$def}" in
        3.5|0) echo 0 ;;
        7)     echo 1 ;;
        14)    echo 2 ;;
        28)    echo 3 ;;
        *) echo "ERROR: unsupported NMT_CPU_SPEED '${NMT_CPU_SPEED}'" >&2; return 1 ;;
    esac
}

# --- shared NEX helpers ----------------------------------------------------
nex_die() { echo "NEX VERIFY FAILED ($NEXFILE): $1" >&2; exit 1; }
nex_hex() { dd if="$NEXFILE" bs=1 skip="$1" count="$2" status=none \
                | od -An -tx1 | tr -d ' \n'; }

nex_check_header() {  # banks_csv pc_hex sp_hex entrybank
    local banks=$1 pc=$2 sp=$3 entry=$4 nbanks
    [[ $(nex_hex 0 4) == "4e657874" ]]      || nex_die "magic 'Next'"
    [[ $(nex_hex 4 4) == "56312e32" ]]      || nex_die "version string not V1.2"
    [[ $(nex_hex 8 1) == "00" ]]            || nex_die "RAM-required byte != 0 (768K)"
    nbanks=$(nex_hex 9 1)
    nbanks=$((16#$nbanks))
    [[ "$nbanks" == $(awk -F, '{print NF}' <<<"$banks") ]] \
                                            || nex_die "bank count $nbanks"
    [[ $(nex_hex 10 1) == "00" ]]           || nex_die "unexpected loading-screen flags"
    [[ $(nex_hex 12 2) == "$sp" ]]          || nex_die "SP"
    [[ $(nex_hex 14 2) == "$pc" ]]          || nex_die "PC"
    for b in $banks; do
        [[ $(nex_hex $((18+b)) 1) == "01" ]] || nex_die "bank $b not in bank map"
    done
    [[ $(nex_hex 135 3) == "030105" ]]      || nex_die "core version != 3.01.05"
    [[ $(nex_hex 139 1) == "0$entry" ]]      || nex_die "entry bank != $entry"
    return 0
}

# R4 byte-diff: payload vs original.  Args: payloadfile report ranges_csv.
# A diff byte is accepted only inside a documented range (hexhex-hexhex).
nex_romdiff() {
    local payload=$1 report=$2 ranges=$3
    LC_ALL=C perl -e '
        my ($orig, $new, $report, $ranges) = @ARGV;
        local $/;
        open my $O, "<", $orig or die; my $o = <$O>;
        open my $N, "<", $new   or die; my $n = <$N>;
        die "size mismatch" unless length($o) == length($n);
        my (@diff, @bad);
        for my $i (0 .. length($o) - 1) {
            my ($a, $b) = (substr($o, $i, 1), substr($n, $i, 1));
            next if $a eq $b;
            push @diff, sprintf("\$%04X  %02X -> %02X\n", $i, ord($a), ord($b));
            my $ok = 0;
            for my $r (split ",", $ranges) {
                my ($lo, $hi) = map { hex } split "-", $r;
                $ok = 1 if $i >= $lo && $i <= $hi;
            }
            push @bad, $i unless $ok;
        }
        if (@bad) {
            printf STDERR "unexpected ROM diffs outside documented ranges at: %s\n",
                join(", ", map { sprintf("\$%04X", $_) } @bad);
            exit 1;
        }
        open my $R, ">", $report or die;
        print $R "NextMT R4 byte-diff: original 48K ROM vs shipped image\n",
                 "allowed patch ranges: $ranges\n",
                 "differing bytes: ", scalar(@diff), "\n",
                 @diff;
        exit 0;
    ' "$ROM" "$payload" "$report" "$ranges"
}

# ============================================================================
# target: M0 -- Ghost Spectrum spike (out/nextmt_m0.nex)
# ============================================================================
build_m0() {
    local speed nexpay
    speed=$(speed_imm 3.5)
    echo "== building out/nextmt_m0.nex (NEXTREG \$07 = $speed; 0=3.5MHz 3=28MHz)"
    NEXFILE=out/nextmt_m0.nex
    sjasmplus --nologo -DNMT_CPU_SPEED=$speed src/nextmt_m0.asm

    hex() { dd if="$NEXFILE" bs=1 skip="$1" count="$2" status=none \
                | od -An -tx1 | tr -d ' \n'; }
    nex_check_header "6,9" "00c0" "feff" 9
    size=$(stat -c%s "$NEXFILE")
    [[ "$size" == $((HDR + 2*$ROM_SIZE)) ]] || nex_die "file size $size"

    # payload 1: patched ROM image
    nexpay="$TMPDIR_LOCAL/bank6.bin"
    dd if="$NEXFILE" bs=1 skip=$HDR count=$ROM_SIZE status=none > "$nexpay"
    nex_romdiff "$nexpay" out/romdiff_m0.txt "1539-1554"
    LC_ALL=C perl -e 'local $/; my $n=<>; my $b="\x7F"."2026 NEXTMT MULTITASKING O"."\xD3";
        exit(substr($n,0x1539,28) eq $b ? 0 : 1);' "$nexpay" \
        || nex_die "boot banner patch not present as expected"

    # payload 2: bootstrap bank (entry bank 9), code-signature checks
    nexpay="$TMPDIR_LOCAL/bank9.bin"
    dd if="$NEXFILE" bs=1 skip=$((HDR + ROM_SIZE)) count=$ROM_SIZE status=none > "$nexpay"
    LC_ALL=C perl -0777 -e '
        my $b = <>;
        exit 1 if index($b, "\xF3\xED\x56\xED\x91\x07") != 0;
        exit 2 if index($b, "\xED\x91\x50\x0C\xED\x91\x51\x0D\xED\x91\x52\x0A\xED\x91\x53\x0B\xED\x91\x54\x14\xED\x91\x55\x15") < 0;
        exit 3 if index($b, "\xED\x91\x56\x16\xED\x91\x57\x17\xC3\x00\x00") < 0;
        ' "$nexpay"
    case $? in
        1) nex_die "bootstrap must start DI / IM 1 / NEXTREG \$07" ;;
        2) nex_die "slots 0-5 takeover (pages 12,13,10,11,20,21) not found" ;;
        3) nex_die "slot 6/7 takeover + JP \$0000 tail not found" ;;
    esac
    echo "== OK: $NEXFILE verified (header, bank map, ROM diff, bootstrap)"
}

# ============================================================================
# target: M1 -- minimal kernel (out/nextmt_m1.nex)
# build_m1 [diag] -- "diag" adds the NMT_DIAG screen instrumentation and
# produces out/nextmt_m1_diag.nex instead
# ============================================================================
build_m1() {
    local speed nexpay diag=${1:-}
    speed=$(speed_imm 28)
    local nextra_def=""
    local out=out/nextmt_m1
    if [[ "$diag" == "diag" ]]; then
        nextra_def="-DNMT_DIAG=1"
        out=out/nextmt_m1_diag
        export NMT_M1DIAG=1
        echo "== building $out.nex (NEXTREG \$07 = $speed; DIAG on)"
    else
        unset NMT_M1DIAG
        echo "== building $out.nex (NEXTREG \$07 = $speed; 0=3.5MHz 3=28MHz)"
    fi
    NEXFILE=$out.nex
    sjasmplus --nologo -DNMT_CPU_SPEED=$speed $nextra_def \
              -I src src/nextmt_m1.asm

    hex() { dd if="$NEXFILE" bs=1 skip="$1" count="$2" status=none \
                | od -An -tx1 | tr -d ' \n'; }
    nex_check_header "6,8,9" "00c0" "feff" 9
    size=$(stat -c%s "$NEXFILE")
    [[ "$size" == $((HDR + 3*$ROM_SIZE)) ]] || nex_die "file size $size"

    # payload 1: patched ROM image
    nexpay="$TMPDIR_LOCAL/bank6.bin"
    dd if="$NEXFILE" bs=1 skip=$HDR count=$ROM_SIZE status=none > "$nexpay"
    nex_romdiff "$nexpay" out/romdiff_m1.txt \
        "0038-0051,0066-0069,04C2-04E9,1539-1554"
    LC_ALL=C perl -e 'local $/; my $n=<>;
        my $b="\x7F"."2026 NEXTMT MULTITASKING O"."\xD3";
        exit 1 if substr($n,0x1539,28) ne $b;
        # tick stub $0038: PUSH AF/BC/DE/HL, EX AF,etc prefix check
        exit 2 if index($n, "\xF5\xC5\xD5\xE5\x08\xF5\x08\xD9\xC5\xD5\xE5\xD9\xDD\xE5\xFD\xE5\xED\x57\xF5\xED\x91\x51\x10\xC3\x00\x20") != 0x38;
        # resume stub $04C2: NEXTREG $51,13; wait for /INT release
        # (select $22 via $243B, poll $253B until bit7 clear); pops
        exit 3 if index($n, "\xED\x91\x51\x0D\x01\x3B\x24\x3E\x22\xED\x79\x06\x25\xED\x78\x07\x38\xFB\xF1\xED\x47\xFD\xE1\xDD\xE1") != 0x4C2;
        # NMI stub $0066: NEXTREG $02 bit 1 = hard reset (LATER-CH+1 intact)
        exit 4 if index($n, "\xED\x91\x02\x02") != 0x66;
        exit 0;' "$nexpay"
    case $? in
        1) nex_die "boot banner patch not present as expected" ;;
        2) nex_die "tick stub at \$0038 does not match design" ;;
        3) nex_die "resume stub at \$04C2 does not match design" ;;
        4) nex_die "NMI stub at \$0066 does not match design" ;;
    esac

    # payload 2: kernel bank 8 -- k_tick at page 16 offset 0
    nexpay="$TMPDIR_LOCAL/bank8.bin"
    dd if="$NEXFILE" bs=1 skip=$((HDR + ROM_SIZE)) count=$ROM_SIZE status=none > "$nexpay"
    LC_ALL=C perl -0777 -e '
        my $b = <>;
        exit 1 if index($b, "\x3A") != 0;              # LD A,(k_cur) at k_tick
        exit 2 if index($b, "\xCD") != 3;             # CALL k_tcbhl follows
        exit 3 if index($b, "\x7E\x23\xED\x92\x52") < 0;   # (HL) -> NEXTREG $52,A
        exit 4 if index($b, "\x7E\x23\xED\x92\x57") < 0;   # ... $57,A
        exit 5 if index($b, "\xED\x7B") < 0;               # LD SP,(nn)
        # SP save into TCB+2: LD DE,(nn); INC HL; INC HL; LD (HL),E; INC HL; LD (HL),D
        exit 9 if index($b, "\x23\x23\x73\x23\x72") < 0;
        # TCB maps: task0 slots2-7 = 10,11,20,21,22,23 + priv 10;
        #           task1 slots2-7 = 5,24,25,26,27,28  + priv 5
        exit 6 if index($b, "\x0A\x0B\x14\x15\x16\x17\x00\x00\x0A\x00") < 0;
        exit 7 if index($b, "\x05\x18\x19\x1A\x1B\x1C\x00\x00\x05\x00") < 0;
        exit 8 if index($b, "\xC3\xC2\x04") < 0;            # JP $04C2 handover
        exit 0;' "$nexpay"
    case $? in
        1) nex_die "kernel bank must start with k_tick (LD A,(k_cur))" ;;
        2) nex_die "k_tick CALL k_tcbhl not found at start of kernel" ;;
        3) nex_die "kernel slot-2 NEXTREG write sequence missing" ;;
        4) nex_die "kernel slot-7 NEXTREG write sequence missing" ;;
        5) nex_die "kernel LD SP,(nn) missing" ;;
        6) nex_die "task 0 TCB page map not found" ;;
        7) nex_die "task 1 TCB page map not found" ;;
        8) nex_die "kernel JP \$04C2 (resume handover) missing" ;;
        9) nex_die "kernel SP-save into TCB+2 sequence missing/corrupt" ;;
    esac

    # payload 3: bootstrap bank (entry bank 9)
    nexpay="$TMPDIR_LOCAL/bank9.bin"
    dd if="$NEXFILE" bs=1 skip=$((HDR + 2*ROM_SIZE)) count=$ROM_SIZE status=none > "$nexpay"
    LC_ALL=C perl -0777 -e '
        my $b = <>;
        my @pats = (
            [ 1, "\xF3\xED\x56\xED\x91\x07"],        # DI / IM 1 / NEXTREG $07
            [ 2, "\xED\x91\x51\x0D"],                # NEXTREG $51,13 (ROM high)
        );
        # diag task blobs write no border (kernel owns it in diag builds)
        push @pats, [ 3, "\xD3\xFE"] unless $ENV{NMT_M1DIAG};
        push @pats,
            [ 4, "\x00\x80"],                         # ctx block: PC = $8000
            [ 5, "\xC3\xC2\x04"],                     # boot tail JP $04C2
        ;
        for my $p (@pats) {
            my $i = index($b, $p->[1]);
            if ($i < 0 || ($p->[0] == 1 && $i != 0)) { exit $p->[0]; }
        }
        exit 0;' "$nexpay"
    case $? in
        1) nex_die "bootstrap must start DI / IM 1 / NEXTREG \$07" ;;
        2) nex_die "bootstrap NEXTREG \$51,13 not found" ;;
        3) nex_die "task blob OUT (\$FE) not found in bootstrap bank" ;;
        4) nex_die "task startup context (PC=\$8000) not found" ;;
        5) nex_die "boot-tail JP \$04C2 not found" ;;
    esac
    echo "== OK: $NEXFILE verified (header, bank map, ROM diff, kernel, bootstrap)"
}

# ============================================================================
# target: M2 -- task factory (out/nextmt_m2.nex); M4 -- the fresh plain-only
# milestone ROM (out/nextmt_m4.nex), same checks with M4=1; M5 -- the NMT_TRACE
# diagnostic variant (out/nextmt_m5.nex), same checks with M4=1 M5=1
# ============================================================================
build_m2() {
    local speed nexpay diag=${1:-}
    speed=$(speed_imm 28)
    local nextra_def=""
    local msrc=src/nextmt_m2.asm mbase=nextmt_m2
    if [[ "${M4:-0}" == "1" ]]; then
        msrc=src/nextmt_m4.asm
        mbase=nextmt_m4
        [[ -n "${BD:-}" ]] || take_build_id   # once per invocation (shared by m4+m5 in "all")
        nextra_def="$nextra_def -DNMT_BD1=$BD1 -DNMT_BD0=$BD0"
        echo "== (M4 boot banner version zone: $VZONE)"
    fi
    if [[ "${M5:-0}" == "1" ]]; then
        # NMT_TRACE diagnostic variant of M4: same source, same ROM patches,
        # own banner and output name; no diag/rec flags
        mbase=nextmt_m5
        nextra_def="$nextra_def -DNMT_TRACE=1"
        echo "== (TRACE ROM build, version zone: $VZONE)"
    fi
    local out=out/$mbase
    if [[ "$diag" == "diag" ]]; then
        nextra_def="-DNMT_DIAG=1"
        out=out/nextmt_m2_diag
        echo "== building $out.nex (NEXTREG \$07 = $speed; DIAG on)"
    elif [[ "$diag" == "rec" ]]; then
        nextra_def="-DNMT_REC=1"
        out=out/nextmt_m2_rec
        echo "== building $out.nex (NEXTREG \$07 = $speed; OCTAL RECORDER on)"
    elif [[ "$diag" == "probe" ]]; then
        # 31JT: the LOAD-path probe ROM (NMT_LOADPROBE) -- the plain M4
        # kernel plus border beacons: k_sys_load entry (white), .tapok
        # (yellow), k_modrun's module handoff (cyan) and the engine's
        # k_ldstage mirrored onto the border at every stage write
        # (colour = stage & 7).  A total freeze leaves the last reached
        # phase's colour standing.  The ROM payload is the plain M4 one;
        # the border-write ban is waived for the probe as for diag/rec.
        nextra_def="$nextra_def -DNMT_LOADPROBE=1"
        out=out/nextmt_m4_probe
        echo "== building $out.nex (NEXTREG \$07 = $speed; LOADPROBE on)"
    elif [[ "$diag" == "ipcp" ]]; then
        # 31KJ: the IPC probe ROM (NMT_IPCPROBE) -- the plain M4 kernel
        # plus border beacons through the 4g/4h keyword flights: BLUE =
        # sc_recv/send_stub runtime entry, RED = the RECV operand scanned,
        # MAGENTA = the operand cells staged (about to park), CYAN =
        # recv_cont (the syscall returned), YELLOW = the kernel fn
        # entered, WHITE = the wrong-half fail path, BLACK = a block
        # armed, GREEN = the immediate data return, BRIGHT MAGENTA =
        # the mask-0 publish return.  A hang leaves the last reached
        # phase's colour standing; the probe build also moves
        # send_stub $38AC -> $38E0 (the beacons grow sc_recv past it).
        # The border-write ban is waived for the probe as for diag/rec.
        nextra_def="$nextra_def -DNMT_IPCPROBE=1"
        out=out/nextmt_m4_ipcp
        echo "== building $out.nex (NEXTREG \$07 = $speed; IPCPROBE on)"
    else
        echo "== building $out.nex (NEXTREG \$07 = $speed)"
    fi
    NEXFILE=$out.nex
    sjasmplus --nologo -DNMT_CPU_SPEED=$speed $nextra_def \
              -I src "$msrc"

    hex() { dd if="$NEXFILE" bs=1 skip="$1" count="$2" status=none \
                | od -An -tx1 | tr -d ' \n'; }
    nex_check_header "6,8,9" "00c0" "feff" 9
    size=$(stat -c%s "$NEXFILE")
    [[ "$size" == $((HDR + 3*$ROM_SIZE)) ]] || nex_die "file size $size"

    # payload 1: patched ROM image
    nexpay="$TMPDIR_LOCAL/bank6.bin"
    dd if="$NEXFILE" bs=1 skip=$HDR count=$ROM_SIZE status=none > "$nexpay"
    if [[ "$diag" == "diag" ]]; then
        nex_romdiff "$nexpay" out/romdiff_m2diag.txt \
            "0038-0051,0066-006D,04C2-0604,1539-1554,0E4D-0E4F"
    elif [[ "$diag" == "rec" ]]; then
        # NMT_REC also patches $0008 (the RST 08 walk hook into
        # k_walkcap) and the NMI slot into a magenta freeze
        nex_romdiff "$nexpay" out/romdiff_m2rec.txt \
            "0008-000F,0038-0051,0066-006C,04C2-0604,1539-1554"
    else
        # 31GB: 0767-07EF (was 07BF) -- k_wpcl, the wild-park PC latch,
        # takes the dead stock tape-loading state machine at $07B6-
        # $07EF (scanrefs zero refs, no fall-through, tape pilot dead)
        local rrange="0008-000F,0038-0051,0066-0069,04C2-0604,075D-0766,075A-075C,0767-07EF,07F0-088F,1539-1554"
        # 31HU: 060F-0610/0632-0633 (the SAVE-ETC CALL targets -> cat_num /
        # drv_parse), 1B14 (the P-CAT class byte -> $0B; the 1B15-16 DEFW
        # returns to stock but stays listed), 14FA-1507 ("Drive needed"),
        # 31JR 3a: 1525-1536 (report R "Save error", the stock "Tape
        # loading error" footprint, dead on this system)
        # 31JS 4c: 2500-2502 (S-LOOP-1's LD HL,$2596 -> JP sc_loop),
        # 0890-08B3 (sc_task + 31KA taskc_stub: the retired latch band +
        # the dead stock tape-load control code; ME-CONTRL at $08B6 stays
        # clear)
        # 31KA 4d: 0095-0203 (the token display table re-emitted: TASK_N
        # at $D3, CLOSE # -> TASK_C at $D4, -1 byte; supersedes 0131-0136),
        # 006A-0072 (taskc_tail, the dead stock NMI continuation),
        # 1B02-1B05 (P-CLOSE: class $06 -> $08, DEFW -> taskc_stub)
        # 31KC 4e: 1B06-1B08 (P-FORMAT: class $0A -> bare $00, DEFW ->
        # stub_reset $075D -- FORMAT retired, token $D0 = REBOOT; the
        # FORMAT -> REBOOT display swap is inside the 0095-0204 re-emit)
        # 31KE 4f: the LLIST -> TASK_L display swap grows the re-emit to
        # 0095-0204 (flush against MAIN-KEYS at $0205), 1ADC-1ADE
        # (P-LLIST: class $05 -> bare $00, DEFW -> taskl_stub; the
        # stub itself rides inside the existing 0767-07EF allowance)
        # 31KH 4g/4h: 1B0A-1B0F (P-MOVE -> P-SEND: [$08][$2C][$06][$00]
        # [DEFW send_stub], an exact 6-byte fit), 386E-3936 (the S-LOOP-1
        # walk relay RELOCATED from $07A3 into the stock ROM's own dead
        # $FF filler, + sc_recv the $D6 RECV function + send_stub + the
        # 8c EXPAND-ONE scroll wrapper split across $3920-$3924 (ROM
        # half) and $392C-$392D (its ei/ret tail); the VERIFY -> RECV /
        # MOVE -> SEND display swaps ride inside the 0095-0204 re-emit;
        # the old $07A3-$07B5 relay home reverts to stock tape bytes --
        # still covered by the 0767-07EF allowance; 31KJ: 3920 covers
        # the IPC-probe build's send_stub at $38E0, the plain build's
        # $38AC sits inside), 0D2D-0D2F (8c: EXPAND-ONE's CALL $0E00
        # repointed at the wrapper; the stock LD B,$18 at $0D2B stays).
        # 10c: the range end extends past the 8c wrapper to 3955 --
        # sc_kinfo (the $D5 K_INFO function, MERGE retired) sits at
        # 392E-3955 in the dead filler, below the $39E0 spray strip
        # 6a: cat_chunk (3956-396B) and 6aa: drv_tail (drv_parse's
        # relocated body, 396C-39DA) continue the same filler
        [[ "$mbase" == "nextmt_m4" || "$mbase" == "nextmt_m5" ]] && rrange="$rrange,060F-0610,0632-0633,1B12-1B14,1B15-1B16,14FA-1507,1525-1536,2500-2502,0890-08B3,0095-0204,006A-0072,1B02-1B05,1B06-1B08,1ADC-1ADE,1B0A-1B0F,386E-39DB,0D2D-0D2F"
        nex_romdiff "$nexpay" out/romdiff_${mbase#nextmt_}.txt "$rrange"
    fi
    LC_ALL=C perl -e 'local $/; my $diag = shift @ARGV; my $m4 = shift @ARGV; my $m5 = shift @ARGV; my $vz = shift @ARGV; my $n=<>;
        my $txt = $m5 ? " NEXTMT TRACE ROM    O" : " NEXTMT MULTITASKING O";
        my $b = $m4 ? chr(0x7F).$vz.$txt.chr(0xD3) : chr(0x7F)."2026 NEXTMT MULTITASKING O".chr(0xD3);
        exit 1 if substr($n,0x1539,28) ne $b;
        # tick stub at $0038 (context push + JP k_wpcl -- 31GB: the
        # NEXTREG $51,16 moved into k_wpcl so the wild-park PC latch
        # reads [SP+22] through the LIVE slot 1 of the parked task)
        exit 2 if index($n, "\xF5\xC5\xD5\xE5\x08\xF5\x08\xD9\xC5\xD5\xE5\xD9\xDD\xE5\xFD\xE5\xED\x57\xF5\xC3") != 0x38;
        # resume stub at $04C2: NEXTREG $51,13; the 31EN RESUME LATCH
        # (31JY: the landing-PC store moved $088A/$088B -> $000B/$000C,
        # the dead k_errw filler -- the pre-31JY signature here still
        # demanded the old cells and set -e killed EVERY m4 build
        # silently at exit 3 right after the romdiff, so the bank-8
        # and bootstrap checks below never ran since 31JY); pops
        exit 3 if index($n, "\xED\x91\x51\x0D\x21\x16\x00\x39\x7E\x32\x0B\x00\x23\x7E\x32\x0C\x00\x00\xF1\xED\x47\xFD\xE1\xDD\xE1\xD9\xE1\xD1\xC1\xD9\x08\xF1\x08\xE1\xD1\xC1\xF1\xFB\xED\x4D") != 0x4C2;
        # k_sysret at $04EA: NEXTREG $51,13 ; EI ; RET
        exit 4 if index($n, "\xED\x91\x51\x0D\xFB\xC9") != 0x4EA;
        # USR stubs (hardened): DI ; PUSH AF ; NEXTREG $51,kernel ; JP k_disp_*
        # (substr: the two stubs are byte-identical up to the JP operand,
        # an index() would always find the first at $04F0)
        exit 5 if substr($n,0x4F0,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3";
        exit 6 if substr($n,0x4FA,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3";
        # kill/active/visible stubs (2026-11-17): DI ; PUSH AF ; NEXTREG
        # $51,kernel; JP -- same shape at $0504 / $050E / $0518, all builds
        exit 16 if substr($n,0x504,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3";
        exit 17 if substr($n,0x50E,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3";
        exit 18 if substr($n,0x518,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3";
        # M4-only: resume stub (2026-11-18) at $0522, same hardened shape
        # (after the info-call consolidation, pause is at $0518 and $052C
        # is pristine again; m2 keeps its diag trap at $052C, so m4-gated)
        exit 19 if ($m4 && substr($n,0x522,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3");
        # M4-only: IPC stubs (2026-11-18) at $052C / $0536
        exit 20 if ($m4 && substr($n,0x52C,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3");
        exit 21 if ($m4 && substr($n,0x536,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3");
        # M4-only: load/save stubs (2026-11-19) at $0540 / $054A / $0554
        exit 22 if ($m4 && substr($n,0x540,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3");
        # M4-only: LOAD stub -- USR 1354 REMOVED from the BASIC API
        # (2026-12-18): the slot returns $FF01 (LD BC,$FF01 / RET / NOPs);
        # fn 13 itself stays (the keyword LOAD trampoline dispatches it)
        exit 23 if ($m4 && substr($n,0x54A,7) ne "\x01\x01\xFF\xC9\x00\x00\x00");
        exit 24 if ($m4 && substr($n,0x554,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3");
        # M4-only: SA-ALL at $075A patched with JP $0560 (LOAD keyword tramp)
        exit 25 if ($m4 && substr($n,0x75A,3) ne "\xC3\x60\x05");
        # M4-only: CAT_TAP stub (2026-11-19) at $0590, same hardened shape
        exit 26 if ($m4 && substr($n,0x5C5,7) ne "\xF3\xF5\xED\x91\x51\x10\xC3");
        # M4-only: P-CAT: 31HU rides CLASS-0B (the class byte at $1B14 =
        # $0B, CAT shares SAVE-ETC operand machinery) -- the $1B15-16
        # DEFW returned to STOCK ($1793) and only stays listed in rrange;
        # the old check (DEFW -> $05CF trampoline) was stale since 31HU
        # and failed every m4 build silently (set -e exits before the
        # nex_die case can print)
        exit 27 if ($m4 && substr($n,0x1B14,1) ne "\x0B");
        # M4-only: SOFT RESET stub (2026-11-29) at $075D: DI ; NEXTREG
        # $56,18 (bootstrap page 18 into slot 6) ; JP rst9 (bank 9, $C000+)
        exit 28 if ($m4 && substr($n,0x75D,6) ne "\xF3\xED\x91\x56\x12\xC3");
        exit 29 if ($m4 && do { my $t = unpack("v", substr($n, 0x761, 2));
                               $t < 0xC000 || $t >= 0xE000 });
        # 31JS 4c: the TASK_N display entry at $0131 ("TASK_N", $80 on N)
        exit 30 if ($m4 && substr($n,0x131,6) ne "\x54\x41\x53\x4B\x5F\xCE");
        # 31JV/31KH walk relay: the $2500 LD HL,$2596 -> JP sc_loop, which
        # lives at $386E since the 31KH relocation (the old $07A3 home
        # reverted to dead stock tape bytes -- the stale pre-31KH checks
        # here demanded JP $07A3 / CP $D3 at $07A3 and were unreachable
        # anyway behind the dead exit-3 above)
        exit 31 if ($m4 && substr($n,0x2500,3) ne "\xC3\x6E\x38");
        # 31JV guard: the k_mkroom RET must be intact at $07A2
        exit 34 if ($m4 && substr($n,0x7A2,1) ne "\xC9");
        # 31KH sc_loop at $386E opens with CP $D3 (the TASK_N divert);
        # 10c: CP $D5 (the K_INFO divert) sits at $3873, CP $D6 (the
        # RECV divert) at $3878 (the 10c divert grew the relay by 5)
        exit 32 if ($m4 && substr($n,0x386E,2) ne "\xFE\xD3");
        exit 40 if ($m4 && substr($n,0x3873,2) ne "\xFE\xD5");
        exit 35 if ($m4 && substr($n,0x3878,2) ne "\xFE\xD6");
        # 8c EXPAND-ONE scroll wrapper: the $0D2D CALL repointed at the
        # wrapper (stock LD B,$18 at $0D2B intact, stock POP AF/DEC A at
        # $0D30 intact); ROM half at $3920 = DI; NEXTREG $51,16 (the
        # Z80N native ED 91 -- the first attempt hand-rolled the $243B
        # select port and remapped NOTHING, crashing task 0) -- fetch
        # continues in the KERNEL page at the same address; ei/ret tail
        # at $392C
        exit 36 if ($m4 && substr($n,0x0D2B,2) ne "\x06\x18");
        exit 37 if ($m4 && substr($n,0x0D2D,3) ne "\xCD\x20\x39");
        exit 38 if ($m4 && substr($n,0x3920,5) ne "\xF3\xED\x91\x51\x10");
        exit 39 if ($m4 && substr($n,0x392C,2) ne "\xFB\xC9");
        # 6aa: drv_parse at $0811 is now a 3-byte JP drv_tail ($396C)
        exit 40 if ($m4 && substr($n,0x811,3) ne "\xC3\x6C\x39");
        # 6aa: drv_tail ends with the two staged raises (F Invalid file
        # name, O Drive# needed) at $39D7-$39DA
        exit 41 if ($m4 && substr($n,0x39D8,4) ne "\xCF\x0E\xCF\x17");
        # 31JS 4c: sc_task opens with CALL SYNTAX-Z ($2530)
        exit 33 if ($m4 && substr($n,0x85E,3) ne "\xCD\x30\x25");
        # per-function wiring: both JP targets in the kernel window ($2000-
        # $3FFF) and DIFFERENT from each other (create != switch)
        my $t1 = unpack("v", substr($n, 0x4F7, 2));
        my $t2 = unpack("v", substr($n, 0x501, 2));
        exit 9 if ($t1 < 0x2000 || $t1 >= 0x4000
                 || $t2 < 0x2000 || $t2 >= 0x4000 || $t1 == $t2);
        # NMI stub at $0066: release = hard reset; diag = k_trap funnel
        exit 7 if ($diag ne "diag" && $diag ne "rec" &&
                  index($n, "\xED\x91\x02\x02") != 0x66);
        # NMT_REC: the $0066 slot jumps into the context-capture funnel
        # (k_nmi_rom at $05C0: NEXTREG $55,16 + safe-stack + register
        # pushes + JP k_nmi_trap), so every freeze is a full dump
        exit 14 if ($diag eq "rec" &&
                    substr($n, 0x66, 3) ne "\xC3\xC0\x05");
        exit 15 if ($diag eq "rec" &&
                    substr($n, 0x5C0, 4) ne "\xED\x91\x55\x10");
        exit 8 if ($diag eq "diag" && index($n, "\xF3\xED\x91\x51\x10\xC3") != 0x66);
        # diag CL-LINE wild-fill checkpoint: JP cguard at $0E4D (plain m2
        # keeps the pristine AND $07/RRCA there -- the plain romdiff
        # range list does not include 0E4D, so any stray patch fails it)
        exit 10 if ($diag eq "diag" && substr($n, 0x0E4D, 3) ne "\xC3\x34\x05");
        exit 11 if ($diag eq "diag" && substr($n, 0x534, 4) ne "\xF5\x7C\xFE\x40");
        exit 0;' "$diag" "${M4:-0}" "${M5:-0}" "$VZONE" "$nexpay"
    case $? in
        1) nex_die "boot banner patch not present as expected" ;;
        2) nex_die "tick stub at \$0038 does not match design" ;;
        3) nex_die "resume stub at \$04C2 does not match design" ;;
        4) nex_die "k_sysret at \$04EA does not match design" ;;
        5) nex_die "TASK_CREATE USR stub (DI-hardened) not present at \$04F0" ;;
        6) nex_die "TASK_SWITCH_VISIBLE USR stub (DI-hardened) not present at \$04FA" ;;
        7) nex_die "NMI stub at \$0066 does not match design" ;;
        8) nex_die "diag NMI funnel at \$0066 does not match design" ;;
        9) nex_die "USR stub JP targets invalid or identical (create/switch wiring)" ;;
        10) nex_die "diag CL-LINE checkpoint JP cguard not present at \$0E4D" ;;
        11) nex_die "diag CL-LINE cguard signature not present at \$0534" ;;
        14) nex_die "rec NMI funnel JP k_nmi_rom not present at \$0066" ;;
        15) nex_die "rec NMI capture funnel not present at \$05C0" ;;
        16) nex_die "TASK_KILL USR stub (DI-hardened) not present at \$0504" ;;
        17) nex_die "TASK_ACTIVE USR stub (DI-hardened) not present at \$050E" ;;
        18) nex_die "TASK_PAUSE USR stub (DI-hardened) not present at \$0518" ;;
        19) nex_die "TASK_RESUME USR stub (DI-hardened) not present at \$0522" ;;
        20) nex_die "IPC_PUBLISH USR stub (DI-hardened) not present at \$052C" ;;
        21) nex_die "IPC_READ USR stub (DI-hardened) not present at \$0536" ;;
        22) nex_die "SPAWN_RUN USR stub (DI-hardened) not present at \$0540" ;;
        23) nex_die "LOAD_BAS stub (31CO removed form: LD BC,\$FF01 ; RET) not present at \$054A" ;;
        24) nex_die "SAVE_BAS USR stub (DI-hardened) not present at \$0554" ;;
        25) nex_die "SA-ALL LOAD-keyword patch (JP \$0560) not present at \$075A" ;;
        26) nex_die "CAT_TAP USR stub (DI-hardened) not present at \$05C5" ;;
        27) nex_die "P-CAT DEFW patch (CAT trampoline \$05CF) not present at \$1B15" ;;
        28) nex_die "SOFT RESET USR stub (DI / NEXTREG \$56,18 / JP) not present at \$075D" ;;
        29) nex_die "SOFT RESET stub JP target not inside the bootstrap bank (\$C000-\$DFFF)" ;;
        30) nex_die "TASK_N token display entry not present at \$0131" ;;
        31) nex_die "S-LOOP-1 walk relay JP sc_loop not present at \$2500" ;;
        32) nex_die "sc_loop CP \$D3 divert not present at \$386E" ;;
        33) nex_die "sc_task SYNTAX-Z entry not present at \$085E" ;;
        34) nex_die "k_mkroom RET not intact at \$07A2 (the 31JV collision guard)" ;;
        35) nex_die "sc_loop CP \$D6 divert not present at \$3873" ;;
        36) nex_die "8c: stock LD B,\$18 not intact at \$0D2B" ;;
        37) nex_die "8c: EXPAND-ONE CALL not repointed at \$0D2D" ;;
        38) nex_die "8c: EXPAND-ONE wrapper ROM half not present at \$3920" ;;
        39) nex_die "8c: EXPAND-ONE wrapper ei/ret tail not present at \$3935" ;;
        40) nex_die "6aa: drv_parse JP drv_tail trampoline not present at \$0811" ;;
        41) nex_die "6aa: drv_tail staged raises (F/O) not present at \$39D8" ;;
    esac

    # payload 2: kernel bank 8 -- k_tick at page 16 offset 0
    nexpay="$TMPDIR_LOCAL/bank8.bin"
    dd if="$NEXFILE" bs=1 skip=$((HDR + ROM_SIZE)) count=$ROM_SIZE status=none > "$nexpay"
    LC_ALL=C perl -0777 -e '
        my ($diag, $m4, $b) = @ARGV;
        local $/; open my $B, "<", $b or die; $b = <$B>;
        # the border phase beacon (LD A,$01; OUT ($FE),A ...) was removed
        # in the 2026-11-17 cleanup: no build may open k_tick with a
        # border paint.  The plain build must carry no OUT ($FE),A at
        # all (diag keeps its deliberate magenta freeze traps; NMT_REC
        # keeps the ring visibility verdict paints).
        exit 1 if index($b, "\x3E\x01\xD3\xFE") == 0;
        if ($diag eq "rec") {
            exit 12 if index($b, "\x21\x00\x58") < 0;  # recorder: LD HL,$5800 ring wrap-back
        } else {
            exit 13 if ($diag eq "" && index($b, "\xD3\xFE") >= 0);
        }
        my $ldp = index($b, "\x3A");
        exit 2 if $ldp < 0 || $ldp > 256;  # early LD A,(nn) in the tick head
        exit 3 if index($b, "\x23\x23\x73\x23\x72") < 0; # SP save into TCB+2
        # ROM KEYBOARD service: NEXTREG $52,10 ; LD IY,$5C3A ; CALL $02BF
        exit 4 if index($b, "\xED\x91\x52\x0A\xFD\x21\x3A\x5C\xCD\xBF\x02") < 0;
        exit 5 if index($b, "\xC3\xC2\x04") < 0;      # JP k_resume
        exit 6 if index($b, "\xC3\xEA\x04") < 0;       # JP k_sysret
        exit 7 if index($b, "\xED\xB0") < 0;           # LDIR (zero-fill/copies)
        # M4-only: SPI data-port access (OUT (C),A = ED 79 / IN A,(C) = ED 78)
        exit 14 if ($m4 && index($b, "\xD3\xEB") < 0);
        # M4-only: 8c wrapper kernel half at page-16 offset $1925 (window
        # $3925, 7 bytes): CALL $0E00; NEXTREG $51,13 -- the same-address
        # pairing partner of the ROM half at $3920
        exit 15 if ($m4 && substr($b,0x1925,7) ne "\xCD\x00\x0E\xED\x91\x51\x0D");
        exit 0;' "$diag" "${M4:-0}" "$nexpay"
    case $? in
        1) nex_die "kernel bank must start with k_tick (state save, not the border beacon)" ;;
        2) nex_die "k_tick CALL k_tcbhl not found at start of kernel" ;;
        3) nex_die "kernel SP-save into TCB+2 sequence missing/corrupt" ;;
        4) nex_die "KEYBOARD service for the visible task missing" ;;
        5) nex_die "kernel JP \$04C2 (resume handover) missing" ;;
        6) nex_die "kernel JP \$04EA (syscall return) missing" ;;
        7) nex_die "kernel LDIR (factory/copies) missing" ;;
        12) nex_die "octal recorder digit writer not found in kernel" ;;
        13) nex_die "plain kernel must contain no border (OUT \$FE) writes" ;;
        14) nex_die "M4 kernel missing SPI data-port write (OUT \$EB,A)" ;;
        15) nex_die "8c EXPAND-ONE wrapper kernel half missing at page-16 offset \$1928" ;;
    esac

    # payload 3: bootstrap bank (entry bank 9)
    nexpay="$TMPDIR_LOCAL/bank9.bin"
    dd if="$NEXFILE" bs=1 skip=$((HDR + 2*ROM_SIZE)) count=$ROM_SIZE status=none > "$nexpay"
    LC_ALL=C perl -0777 -e '
        my $diag = shift @ARGV;
        my $b = <>;
        my @pats = (
            [ 1, "\xF3\xED\x56\xED\x91\x07"],        # DI / IM 1 / NEXTREG $07
            [ 2, "\xED\x91\xC0\x00"],                # boot: interrupt pulse mode fix
            [ 3, "\xED\x91\x55\x0A"],                # scratch window -> page 10
            [ 4, "\xC3\x00\x5B"],                    # JP $5B00 staged tail
            [ 5, "\xC3\xC2\x04"],                    # boot tail JP $04C2
        );
        for my $p (@pats) {
            my $i = index($b, $p->[1]);
            if ($i < 0 || ($p->[0] == 1 && $i != 0)) { exit $p->[0]; }
        }
        exit 0;' "$diag" "$nexpay"
    case $? in
        1) nex_die "bootstrap must start DI / IM 1 / NEXTREG \$07" ;;
        2) nex_die "bootstrap interrupt-determinism block missing" ;;
        3) nex_die "bootstrap display-page zero window missing" ;;
        4) nex_die "bootstrap JP \$5B00 handover missing" ;;
        5) nex_die "boot-tail JP \$04C2 not found" ;;
    esac
    echo "== OK: $NEXFILE verified (header, bank map, ROM diff, kernel, bootstrap)"
}

mkdir -p out
TARGETS="${1:-all}"
case "$TARGETS" in
    m0)      build_m0 ;;
    m1)      build_m1 ;;
    m1diag)  build_m1 diag ;;
    m2)      build_m2 ;;
    m2diag)  build_m2 diag ;;
    m2rec)   build_m2 rec ;;
    m4)      M4=1 build_m2 ;;
    m4probe) M4=1 build_m2 probe ;;
    m4ipcp)  M4=1 build_m2 ipcp ;;
    m5)      M4=1 M5=1 build_m2 ;;
    all)     build_m0; build_m1; build_m2; M4=1 build_m2; M4=1 M5=1 build_m2 ;;
    *) echo "usage: $0 [all|m0|m1|m1diag|m2|m2diag|m2rec|m4|m5]" >&2; exit 1 ;;
esac
