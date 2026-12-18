#!/usr/bin/env python3
"""mktap.py -- tokenize 48K BASIC source (.bas text) into .tap files that
NextMT's LOAD reads (stock TAP: per block 2-byte LE length + flag + payload
+ XOR parity; program header type 0).

ROM-faithful rules (verified against a machine-created ground truth,
taptst.tap, 2026-11-22):
  * every integer literal in a statement is followed by the invisible
    6-byte binary form: $0E $00 $00 <lo> <hi> $00.  The ROM's runtime
    scanner (S-DECIMAL $268D / S-STK-DEC $26B5) does NOT re-evaluate the
    decimal text: it skips forward until it finds the $0E marker and
    reads 5 bytes -- without the marker the scan runs on into the
    following bytes of the program and every number is garbage.
  * param1: the ROM's SAVE-without-LINE sentinel $8000 means "no
    auto-run" (NextMT's k_fixup_prog tests param1 high & $C0: $8000
    disables the NEWPPC arm, 0 armed a run from line 0).  --start N
    writes N = autorun from that line.
  * param2: the length of the line chain only (what the stock machines
    record as the program length).  NextMT's LD-CONT settle places
    VARS = PROG + param2 + 1 and writes the VARS terminator itself.

Usage:  python3 tools/mktap.py tests/src/NAME.BAS [more.bas ...] -o tests/tap/
        (default output dir tests/tap, name from source file, .TAP uppercase)
"""
import os, sys

# classic 48K tokens $A5-$FF (keyword text -> token byte), longest first.
# Authoritative source: the ROM's own character set and E-UNSHIFT keyboard
# table (Spectrum48asm.txt line 1149ff / 575ff):
#   AF CODE  B0 VAL  B1 LEN  ...  B8 LN  B9 EXP  BA INT  BB SQR
#   BC SGN   BD ABS BE PEEK C0 USR ... C4 BIN
# (the 2026-11-22 token-table bug: CODE/VAL swapped and the SIN..PEEK run
# shifted +1, so INT encoded as $BB = SQR on the real ROM -- report B
# "Integer out of range" on line 180 of the old SDTEST was SQR's float)
TOKENS = {
    "RND": 0xA5, "INKEY$": 0xA6, "PI": 0xA7, "FN": 0xA8, "POINT": 0xA9,
    "SCREEN$": 0xAA, "ATTR": 0xAB, "AT": 0xAC, "TAB": 0xAD, "VAL$": 0xAE,
    "CODE": 0xAF, "VAL": 0xB0, "LEN": 0xB1, "SIN": 0xB2,
    "COS": 0xB3, "TAN": 0xB4, "ASN": 0xB5, "ACS": 0xB6, "ATN": 0xB7,
    "LN": 0xB8, "EXP": 0xB9, "INT": 0xBA, "BIN": 0xC4,
    "SQR": 0xBB, "SGN": 0xBC, "ABS": 0xBD, "PEEK": 0xBE,
    "USR": 0xC0, "STR$": 0xC1, "CHR$": 0xC2,
    "NOT": 0xC3, "OR": 0xC5, "AND": 0xC6,
    # the 48K comparison operators are SINGLE tokens too (ROM TKN-TABLE:
    # ... BIN $C4, OR $C5, AND $C6, <= $C7, >= $C8, <> $C9, LINE $CA ...,
    # Spectrum48asm.txt "THE 'TOKEN' TABLES" / L0095).  The old table
    # omitted them, so `a>=b` was stored as the two literal characters
    # '<' '=' -- the ROM's expression scanner accepts only the token
    # form and RUN dies with "Syntax error" (SDDIAG line 370).
    "<=": 0xC7, ">=": 0xC8, "<>": 0xC9,
    "LINE": 0xCA, "THEN": 0xCB,
    "TO": 0xCC, "STEP": 0xCD, "DEF FN": 0xCE, "CAT": 0xCF,
    # 31KC roadmap 4e: the $D0 statement is REBOOT (stub_reset soft
    # reset).  The display entry now reads REBOOT; mktap sources use
    # that spelling.  "FORMAT" stays accepted (same token byte; only
    # the display text and the statement moved).
    "REBOOT": 0xD0, "FORMAT": 0xD0,
    "MOVE": 0xD1, "ERASE": 0xD2, "OPEN#": 0xD3,
    # 31KH roadmap 4g: the $D1 statement is SEND ch,val,mask (send_stub;
    # MOVE retired).  The display entry now reads SEND; mktap sources
    # use that spelling.  "MOVE" stays accepted (same token byte; the
    # MOVE syntax is gone, a MOVE line would now be a SEND syntax
    # error at ENTER).
    "SEND": 0xD1,
    # 31KH roadmap 4h: the $D6 expression function is RECV (sc_recv;
    # VERIFY retired).  The display entry now reads RECV; mktap
    # sources use that spelling.  "VERIFY" stays accepted (same token
    # byte; the statement path keeps the stock VERIFY machinery).
    "RECV": 0xD6, "VERIFY": 0xD6,
    # 31JS roadmap 4c: the $D3 expression function (sc_task).  The ROM's
    # display entry now reads TASK_N, and mktap sources use that spelling
    # in expressions; "OPEN#" stays accepted (the stock statement path of
    # $D3 is unchanged, only the display text moved).
    "TASK_N": 0xD3, "CLOSE#": 0xD4,
    # 31KA roadmap 4d: the $D4 statement command (taskc_stub).  The
    # display entry now reads TASK_C; mktap sources use that spelling.
    # "CLOSE#" stays accepted (it emits the same token byte; only the
    # display text moved -- and the statement is TASK_C now).
    "TASK_C": 0xD4,
    # 31KE roadmap 4f: the $E1 statement is TASK_L (the task list).  The
    # display entry now reads TASK_L; mktap sources use that spelling.
    # "LLIST" stays accepted (same token byte; only the display text and
    # the statement moved).
    "TASK_L": 0xE1, "LLIST": 0xE1,
    # 10c: the $D5 expression function is K_INFO (sc_kinfo; MERGE
    # retired).  The display entry now reads K_INFO; mktap sources use
    # that spelling.  "MERGE" stays accepted (same token byte), but its
    # statement meaning is gone: a MERGE line would now be a K_INFO
    # expression in statement position (the stock class-0B quirk).
    "K_INFO": 0xD5, "MERGE": 0xD5, "BEEP": 0xD7, "CIRCLE": 0xD8,
    "INK": 0xD9, "PAPER": 0xDA, "FLASH": 0xDB, "BRIGHT": 0xDC,
    "INVERSE": 0xDD, "OVER": 0xDE, "OUT": 0xDF, "LPRINT": 0xE0,
    "LLIST": 0xE1, "STOP": 0xE2, "READ": 0xE3, "DATA": 0xE4,
    "RESTORE": 0xE5, "NEW": 0xE6, "BORDER": 0xE7, "CONTINUE": 0xE8,
    "DIM": 0xE9, "REM": 0xEA, "FOR": 0xEB, "GOTO": 0xEC, "GOSUB": 0xED,
    "INPUT": 0xEE, "LOAD": 0xEF, "LIST": 0xF0, "LET": 0xF1, "PAUSE": 0xF2,
    "NEXT": 0xF3, "POKE": 0xF4, "PRINT": 0xF5, "PLOT": 0xF6, "RUN": 0xF7,
    "SAVE": 0xF8, "RANDOMIZE": 0xF9, "IF": 0xFA, "CLS": 0xFB,
    "DRAW": 0xFC, "CLEAR": 0xFD, "RETURN": 0xFE, "COPY": 0xFF,
}
# sort longest-first for greedy match
TOK_BY_LEN = sorted(TOKENS.items(), key=lambda kv: -len(kv[0]))

def zx_int_brick(txt, lineno):
    """The invisible binary form the ROM inserts after every integer
    literal: $0E + 5 bytes.  Small ints 0..65535 use the ROM's short
    form ($0E $00 $00 <lo> <hi> $00, seen in the machine ground truth);
    anything else is rejected -- the full float form is not implemented
    and silent mis-encoding is worse than a hard stop."""
    if not txt.isdigit():
        sys.exit("ERROR: line %s: mktap encodes plain integer literals only, "
                 "saw %r (decimals/exponents need the full ZX float form, "
                 "unimplemented)" % (lineno, txt))
    v = int(txt)
    if v > 65535:
        sys.exit("ERROR: line %s: %s exceeds the ROM short-int form "
                 "(0..65535); rewrite the expression (e.g. 65536*N as "
                 "256*256*N)" % (lineno, txt))
    return bytes([0x0E, 0x00, 0x00, v & 0xFF, v >> 8, 0x00])

def tokenize_line(src, lineno=None):
    """One source line (no newline) -> tokenized bytes (without line header)."""
    out = bytearray()
    i, n = 0, len(src)
    while i < n:
        ch = src[i]
        if ch == '"':                       # string literal
            j = src.index('"', i + 1)
            out += b'"' + src[i+1:j].encode() + b'"'
            i = j + 1
            continue
        if ch in ' \t':
            i += 1                      # the stock ROM ENTER-tokenizer drops
            continue                    # spaces outside quotes and REM
                                         # tails; SyLIST auto-inserts the
                                         # iconic space after command tokens,
                                         # so keeping a literal $20 surfaces
                                         # as doubled spaces in every LIST
                                         # (211659-era mttest artifact)
        # REM: rest of line is literal (the machine ground truth also
        # drops the separating space after the REM token: "REM this" is
        # stored as EA followed directly by 'this...')
        up = src[i:i+3].upper()
        if up == "REM" and (i + 3 == n or src[i+3] in ' \t'):
            out.append(TOKENS["REM"])
            out += src[i+3:].lstrip().encode()
            break
        # ELSE: not a 48K token -- it would pass through as raw letters and
        # silently produce a broken program (mttest 631-era bug).  Use the
        # GOTO-skip idiom instead.
        if src[i:i+4].upper() == "ELSE":
            nxt = src[i+4:i+5]
            if nxt == "" or not (nxt.isalnum() or nxt == "$"):
                where = "line %d: " % lineno if lineno else ""
                sys.exit("ERROR: %s%s\nthe 48K ROM has no ELSE clause; "
                         "end the IF-branch with 'GOTO <next line>' and put "
                         "the FAIL path on the fall-through line."
                         % (where, src))
        # numeric literal: the digits plus the mandatory invisible
        # 6-byte binary form (the runtime scanner reads the marker, not
        # the text; taptst ground truth, e.g. "LET test=1" ->
        # f1 'test=1' 0e 00 00 01 00 00)
        # A digit whose previous source char is a letter is part of a
        # variable name (ZX names are letters+digits, e.g. `LET c2=5`),
        # NOT a literal: no binary brick, raw pass-through (the same
        # identifier guard the keyword branch uses; 061241's witprint
        # class). Emits one char at a time: the next name char re-enters
        # this guard (letters via the keyword guard, digits here).
        if ch.isdigit():
            prev = src[i-1] if i else ''
            if prev.isalpha():
                out.append(ord(ch) & 0xFF)
                i += 1
                continue
            j = i
            while j < n and (src[j].isdigit() or src[j] == '.'):
                j += 1
            numtxt = src[i:j]
            nxt = src[j:j+2]
            if numtxt.count('.') or (nxt[:1] in ('E', 'e')
                    and (len(nxt) < 2
                         or nxt[1].isdigit() or nxt[1] in '+-')):
                sys.exit("ERROR: line %s: %r -- mktap encodes plain "
                         "integer literals only" % (lineno, src[i:j+1]))
            out += numtxt.encode()
            out += zx_int_brick(numtxt, lineno)
            i = j
            continue
        if ch == '.' and src[i+1:i+2].isdigit():
            sys.exit("ERROR: line %s: leading-dot literal near %r -- "
                     "mktap encodes plain integer literals only"
                     % (lineno, src[i:i+8]))
        # comparison operators: the token form BEFORE the keyword loop.
        # The keyword word-boundary guard below exists so TO does not
        # match inside TOKEN -- but it would also reject `<=5` (the next
        # char is a digit), and no identifier contains these two-char
        # sequences anyway, so operators match unconditionally.
        pair = src[i:i+2]
        if pair in ("<=", ">=", "<>"):
            out.append(TOKENS[pair])
            i += 2
            continue
        # keyword? (case-insensitive, longest match)
        # Word boundaries on BOTH sides: the next char must not be
        # alnum/$ (so TO does not match inside TOKEN), and the previous
        # source char must not be alnum/$ either -- otherwise the PRINT
        # inside the variable name `witprint` tokenizes as wit+PRINT
        # (061241: `LET witprint=2440` came out as `LET wit PRINT = 2440`).
        # A keyword never legally follows an identifier character: the
        # stock keyboard enters keywords as single keys, never glued to
        # a name (and mktap's own sources always space them).
        matched = False
        prev = src[i-1] if i else ''
        if not (prev.isalnum() or prev == '$'):
            for word, tok in TOK_BY_LEN:
                if src[i:i+len(word)].upper() == word:
                    # word boundary: next char must not be alnum/$ (so TO
                    # doesn't match inside TOKEN etc.)
                    nxt = src[i+len(word):i+len(word)+1]
                    if nxt == "" or not (nxt.isalnum() or nxt == "$"):
                        out.append(tok)
                        i += len(word)
                        matched = True
                        break
        if matched:
            continue
        out.append(ord(ch) & 0xFF)          # numbers, vars (incl. f$), ops
        i += 1
    return bytes(out)

def tokenize_program(text):
    """Full program text -> tokenized payload (lines + $80 end marker)."""
    prog = bytearray()
    for line in text.splitlines():
        line = line.rstrip()
        if not line.strip():
            continue
        parts = line.split(None, 1)
        lineno = int(parts[0])
        body = tokenize_line(parts[1], lineno) if len(parts) > 1 else b""
        prog += lineno.to_bytes(2, "big")
        prog += (len(body) + 1).to_bytes(2, "little")   # length incl. $0D
        prog += body + b"\x0d"
    prog.append(0x80)
    return bytes(prog)

def tap_block(payload, flag):
    body = bytes([flag]) + payload
    parity = 0
    for b in body:
        parity ^= b
    body = body + bytes([parity])       # block = flag + payload + parity
    return len(body).to_bytes(2, "little") + body

def make_tap(name, prog, start=None):
    hdr = bytearray(17)
    hdr[0] = 0x00                       # type 0 = program
    nm = name.upper()[:10]
    hdr[1:11] = nm.encode().ljust(10, b" ")
    hdr[11:13] = len(prog).to_bytes(2, "little")      # data length
    # param1: the ROM's SAVE-without-LINE sentinel $8000 = no auto-run;
    # --start N = autorun from line N.  0 would arm a run from line 0
    # (RUN semantics) -- the surprise the machine tapes never have.
    p1 = 0x8000 if start is None else int(start)
    hdr[13:15] = p1.to_bytes(2, "little")
    # param2: line-chain length only (prog minus its $80 terminator);
    # stock tape loaders/machines record this and NextMT's LD-CONT
    # settle places VARS = PROG + param2 + 1, writing the VARS
    # terminator itself -- so VARS lands right after our payload
    hdr[15:17] = (len(prog) - 1).to_bytes(2, "little")
    return tap_block(bytes(hdr), 0x00) + tap_block(prog, 0xFF)

# ---- 6a raw fixtures: non-program taps for the CAT size/type column ----
# kinds map to the classic tape header types; CAT classifies by the
# same bytes (see swt7_types in src/nextmt_m4.asm):
#   numbers = type 1 (a numeric array),  strings = type 2 (a character
#   array),  screen = type 3 at 16384 (SCREEN$),  code = type 3 at
#   32768,  corrupt = a headerless garbage block (first block is not a
#   19-byte $00-flag header -> CAT shows CORRUPT)
RAW_KINDS = {
    "numbers": (1, ord("A"), 0, 42),
    "strings": (2, ord("B"), 0, 12),
    "screen":  (3, 16384, 16384, 6912),
    "code":    (3, 32768, 32768, 256),
}

def make_raw_tap(kind, name):
    if kind == "corrupt":
        # plausible-looking junk: no valid block structure at all
        return bytes((i * 13 + 5) & 0xFF for i in range(64))
    if kind == "ovf":
        # 6a size-column overflow: a file larger than 65535 bytes (two
        # 40000-byte code blocks after the header, 80028 bytes total) --
        # CAT cannot fit it in the 5-digit size column and prints *****
        ty, p1, p2, dlen = RAW_KINDS["code"]
        dlen = 40000                 # two 40000-byte blocks = 80028 total
        hdr = bytearray(17)
        hdr[0] = ty
        hdr[1:11] = name.upper()[:10].encode().ljust(10, b" ")
        hdr[11:13] = dlen.to_bytes(2, "little")
        hdr[13:15] = p1.to_bytes(2, "little")
        hdr[15:17] = p2.to_bytes(2, "little")
        data = bytes((i * 7 + 3) & 0xFF for i in range(dlen))
        return (tap_block(bytes(hdr), 0x00) + tap_block(data, 0xFF)
                + tap_block(data, 0xFF))
    ty, p1, p2, dlen = RAW_KINDS[kind]
    hdr = bytearray(17)
    hdr[0] = ty
    hdr[1:11] = name.upper()[:10].encode().ljust(10, b" ")
    hdr[11:13] = dlen.to_bytes(2, "little")
    hdr[13:15] = p1.to_bytes(2, "little")
    hdr[15:17] = p2.to_bytes(2, "little")
    data = bytes((i * 7 + 3) & 0xFF for i in range(dlen))
    return tap_block(bytes(hdr), 0x00) + tap_block(data, 0xFF)

def main():
    args = sys.argv[1:]
    outdir = "tests/tap"
    # 6a: --raw KIND NAME -- builds a non-program fixture tap
    # (numbers/strings/screen/code/corrupt) straight into outdir
    if args and args[0] == "--raw":
        kind, name = args[1], args[2]
        out = os.path.join(outdir, name.upper() + ".TAP")
        open(out, "wb").write(make_raw_tap(kind, name))
        print("raw:   %s -> %s (%s)" % (kind, out, name))
        return
    start = None
    if "--start" in args:
        k = args.index("--start")
        start = int(args[k + 1])
        del args[k:k + 2]
    if "-o" in args:
        k = args.index("-o")
        outdir = args[k+1]
        del args[k:k+2]
    os.makedirs(outdir, exist_ok=True)
    for path in args:
        text = open(path).read()
        prog = tokenize_program(text)
        name = os.path.splitext(os.path.basename(path))[0]
        if len(name) > 8:
            sys.exit("ERROR: %s: the base name exceeds 8 characters. "
                     "NextMT's name parser (k_name_arg / drv_tail, roadmap "
                     "6aa) gates the 8.3 base at 8 characters and refuses "
                     "anything longer -- %s.TAP would be an invalid file "
                     "name on the machine (report F / code $FF07)."
                     % (path, name.upper()))
        tap = make_tap(name, prog, start)
        out = os.path.join(outdir, name.upper() + ".TAP")
        open(out, "wb").write(tap)
        print("%s -> %s (%d bytes program, %d bytes tap)" % (path, out, len(prog), len(tap)))

if __name__ == "__main__":
    main()
