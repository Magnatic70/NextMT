#!/usr/bin/env python3
"""detap.py -- parse a .tap file, verify block structure/parity, detokenize
the program block and print it (round-trip check for mktap.py output)."""
import sys

INV = {}
# 48K tokens $A5-$FF -> text
T = {
 0xA5:"RND",0xA6:"INKEY$",0xA7:"PI",0xA8:"FN",0xA9:"POINT",0xAA:"SCREEN$",
 0xAB:"ATTR",0xAC:"AT",0xAD:"TAB",0xAE:"VAL$",0xAF:"CODE",0xB0:"VAL",
 0xB1:"LEN",0xB2:"SIN",0xB3:"COS",0xB4:"TAN",0xB5:"ASN",0xB6:"ACS",0xB7:"ATN",
 0xB8:"LN",0xB9:"EXP",0xBA:"INT",0xBB:"SQR",0xBC:"SGN",0xBD:"ABS",0xBE:"PEEK",
 0xC0:"USR",0xC1:"STR$",0xC2:"CHR$",0xC3:"NOT",0xC4:"BIN",0xC5:"OR",0xC6:"AND",
  0xC7:"<=",0xC8:">=",0xC9:"<>",0xCA:"LINE",
 0xCB:"THEN",0xCC:"TO",0xCD:"STEP",0xCE:"DEF FN",0xCF:"CAT",0xD0:"REBOOT",
 0xD1:"SEND",0xD2:"ERASE",0xD3:"TASK_N",0xD4:"TASK_C",0xD5:"K_INFO",0xD6:"RECV",
 0xD7:"BEEP",0xD8:"CIRCLE",0xD9:"INK",0xDA:"PAPER",0xDB:"FLASH",0xDC:"BRIGHT",
 0xDD:"INVERSE",0xDE:"OVER",0xDF:"OUT",0xE0:"LPRINT",0xE1:"TASK_L",0xE2:"STOP",
 0xE3:"READ",0xE4:"DATA",0xE5:"RESTORE",0xE6:"NEW",0xE7:"BORDER",0xE8:"CONTINUE",
 0xE9:"DIM",0xEA:"REM",0xEB:"FOR",0xEC:"GOTO",0xED:"GOSUB",0xEE:"INPUT",
 0xEF:"LOAD",0xF0:"LIST",0xF1:"LET",0xF2:"PAUSE",0xF3:"NEXT",0xF4:"POKE",
 0xF5:"PRINT",0xF6:"PLOT",0xF7:"RUN",0xF8:"SAVE",0xF9:"RANDOMIZE",0xFA:"IF",
 0xFB:"CLS",0xFC:"DRAW",0xFD:"CLEAR",0xFE:"RETURN",0xFF:"COPY",
}

def detok(prog):
    out = []
    i = 0
    while i < len(prog):
        if prog[i] == 0x80:
            break
        ln = (prog[i] << 8) | prog[i+1]
        lnlen = prog[i+2] | (prog[i+3] << 8)
        body = prog[i+4:i+4+lnlen]
        out.append("%d " % ln)
        j = 0
        while j < len(body):
            b = body[j]
            if b == 0x0D:
                break
            if b in T:
                out.append(T[b])
                if b == 0xEA:  # REM: rest literal
                    out.append(body[j+1:].decode(errors="replace").rstrip("\r"))
                    j = len(body)
                    continue
            else:
                out.append(chr(b))
            j += 1
        out.append("\n")
        i += 4 + lnlen
    return "".join(out)

def main():
    data = open(sys.argv[1], "rb").read()
    pos = 0
    blocks = []
    while pos < len(data):
        ln = data[pos] | (data[pos+1] << 8)
        blk = data[pos+2:pos+2+ln]
        assert len(blk) == ln, "truncated block"
        parity = 0
        for b in blk:
            parity ^= b
        assert parity == 0, "bad parity in block at %d" % pos
        blocks.append(blk)
        pos += 2 + ln
    print("blocks:", len(blocks), "sizes:", [len(b) for b in blocks])
    hdr = blocks[0]
    print("header: flag=%02X type=%d name=%r datalen=%d param1=%d param2=%d" % (
        hdr[0], hdr[1], hdr[2:12].decode(), hdr[12]|hdr[13]<<8,
        hdr[14]|hdr[15]<<8, hdr[16]|hdr[17]<<8))
    prog = blocks[1][1:-1]  # strip flag+parity
    print("--- detokenized program ---")
    print(detok(prog))

if __name__ == "__main__":
    main()
