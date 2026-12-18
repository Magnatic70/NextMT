# tools — mktap.py

`mktap.py` turns plain-text 48K BASIC sources (`.bas`) into `.tap`
files that NextMT's `LOAD` reads, so demo and test programs can be
built on the PC instead of typed on the machine.

## Usage

```sh
python3 tools/mktap.py tests/src/NAME.BAS [more.bas ...] \
        [--start N] [-o OUTPUTDIR]
```

- Output goes to `-o` (default `tests/tap`), file name from the source,
  uppercased, max 8 characters (the 6aa 8.3 base gate).
- `--start N` sets the auto-start line (the TAP header's param1), so
  the program runs by itself on `LOAD` — required for programs spawned
  with `TASK_N "1:NAME.TAP"`. Without it the file loads without
  running.

## Raw (non-program) fixtures — `--raw`

```sh
python3 tools/mktap.py --raw KIND NAME
```

builds a single `.TAP` that is *not* a BASIC program, straight into
`tests/tap/NAME.TAP` — used for testing the CAT size/type columns:

- `numbers` — tape header type 1, a numeric array → CAT shows `NUMBERS`
- `strings` — type 2, a character array → `STRINGS`
- `screen`   — type 3, start address 16384 → `SCREEN`
- `code`     — type 3, start 32768 → `CODE`
- `corrupt`  — headerless garbage; the first block is not a valid
  header, so CAT shows `CORRUPT`
- `ovf`      — a code file above 65535 bytes (two 40000-byte blocks),
  so CAT's five-digit size column prints `*****`

## Source conventions

- Keywords are tokenized with the classic 48K table plus the NextMT
  display swaps: `SEND` (ex-`MOVE`), `RECV` (ex-`VERIFY`), `TASK_N`
  (ex-`OPEN#`), `TASK_C` (ex-`CLOSE#`), `TASK_L` (ex-`LLIST`),
  `REBOOT` (ex-`FORMAT`), `K_INFO` (ex-`MERGE`). The old spellings
  still encode the same bytes.
- **Plain integer literals only** (0-65535): every integer is stored
  with the ROM's invisible 6-byte binary form (`$0E ...`), which the
  runtime scanner requires. Decimals, exponents and negative numbers
  are rejected — rewrite them as expressions (e.g. `a*360/256`, not
  `1.40625`).
- ZX BASIC rules apply to the source: FOR control variables must be a
  single letter, string arrays are `DIM a$(n)` for n+1 elements, and
  so on — the tokenizer does not validate syntax, the machine does.

## Verify with detap.py

```sh
python3 tools/detap.py tests/tap/NAME.TAP
```

prints the header (name, datalen, param1/param2) and detokenizes the
program — a quick round-trip check after building, and the way to
confirm `--start` actually landed in param1.

## Package the GitHub upload with mkgithubzip.sh

```sh
tools/mkgithubzip.sh
```

builds `nextmt-github-upload.zip` at the repo root from
`github-contents/`, mirroring its structure.  First it refreshes the
contents: `NEXTMT.nex` gets the newest ROM from `out/nextmt_m4.nex`,
`emulator/sdcard.img` gets `emulator/testdata/card-combined.img`,
`NextMT-manual.pdf` is regenerated (via `mkmanualpdf.py`) whenever
`NextMT-manual.md` is newer, and
every other file that exists both in `github-contents/` and at the same
relative path in the repo is copied over (which files exist stays
curated — nothing is added or removed).  Files with no repo
counterpart (LICENSE, demo/) are kept as-is.
