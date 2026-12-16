# Tracing the Contra ROM

How the title-fade, intro-text, and sprite-palette investigations were actually done. The findings live in [CONTRA_NOTES.md](CONTRA_NOTES.md) and [TITLE_FADE_SELECT.md](TITLE_FADE_SELECT.md). Nametable stream pointers are a separate path, already written up in [finding_nametable_pointers.md](finding_nametable_pointers.md).

The ROM is `contra_be_v_02` under `/home/g/Repos/ppux-private-projects` (the git root is that parent directory, not the ROM folder).

| File | Role |
|---|---|
| `base.nes` | Untouched image. Opening the project reads this, then applies `romPatches` from the Lua. |
| `base_edited.nes` | Last save. This is the ROM to diff and to boot in the emulator. |
| `base.lua` | Project source: windows, text layers, `romPatches`. |
| `base.ppux` | zlib of `base.lua`. The editor loads this file, not the `.lua`. |

ROM size is 262160 bytes. iNES header is 16 bytes, mapper 23 (VRC2/VRC4), 8×16KB PRG, 16×8KB CHR. File offsets in patches and in these notes include the header and are written as 6 hex digits. CPU addresses are 4 hex digits.

## CPU address to file offset

The mapper swaps 8KB PRG pages into `$8000` and `$A000`. The last two pages stay at `$C000` and `$E000`. Page N is the 8KB block at file `0x10 + N * 0x2000`.

```
file = 0x10 + N * 0x2000 + (cpu - window_base)
```

`window_base` is `$8000`, `$A000`, `$C000`, or `$E000`, whichever window that page is mapped in.

Pages used while tracing this ROM:

| Page N | File base | Mapped at | What lives there |
|---:|---:|---|---|
| 2 | `0x004010` | `$8000` | Sound driver. Bank value `$12` (low nibble is the page). |
| 4 | `0x008010` | `$8000` | Gameplay sprites and metasprites. |
| 8 | `0x010010` | `$8000` | Stage clear, intros, title fade. Bank value `$18`. |
| 14 | `0x01C010` | `$C000` | Fixed bank, low half. Title loop, palette upload, patch caves. |
| 15 | `0x01E010` | `$E000` | Fixed bank, high half. |

A CPU address in a switched window is only meaningful once the page is known. The fixed bank selects it with a trampoline: `LDY #page`, `JSR $F989`, then `JMP` into the routine. Title fade entry is `$FA82` / `$FA8C` with page `$18`. Search the fixed bank for `20 89 F9` (`JSR $F989`) and read the `LDY` immediate in front of it.

CHR starts at file `0x020010`. In the gameplay sprite bank, pattern-table index + `$40` is the CHR index.

## Diff the two ROM files

When a save might not have picked up a patch, compare `base.nes` and `base_edited.nes` at the file range. `base.nes` at a cave is usually `$FF`. The edited file should be the patch bytes.

```python
from pathlib import Path
base = Path("base.nes").read_bytes()
edited = Path("base_edited.nes").read_bytes()
off, n = 0x01FB7C, 64
print("base  ", base[off:off+n].hex())
print("edited", edited[off:off+n].hex())
```

Cluster nearby differing offsets into ranges. A run of `$FF` in the edited file where the previous commit had text means a save wrote the empty padding back. Intro and cutscene strings end in `$FF`, and the printer treats a leading `$FF` as an empty string, so the picture advances with no glyphs.

## Find a routine from a known byte sequence

Search the file for the instruction bytes, then convert the file offset with the table above.

```python
needle = bytes.fromhex("a90620c5ca")  # LDA #$06; JSR $CAC5
print(hex(edited.find(needle)))
```

That search is how `$91EA` (file `0x0111FA`) was tied to the title-fade upload. The same idea works for a pointer word stored little-endian (`D1 92` for `$92D1`) or for an immediate (`ORA #$06` at file `0x01E6B1`).

## Disassembly

`da65` is useful once byte 0 of the input is the first byte of an instruction:

```
da65 --start-addr 0x91E0 --cpu 6502 -o out.s slice.bin
```

`--start-addr` is the CPU address of the first byte of that file. A slice that starts one byte early shifts every following instruction. Palette tables, pointer words, and `$FF` sentinels then show up as opcodes. When the listing disagrees with a byte sequence already found by search, trust the bytes.

Relative branches are checked by hand. The target is the address after the branch plus the signed offset:

```python
def branch_target(pc, offset):
    if offset >= 128:
        offset -= 256
    return (pc + 2 + offset) & 0xFFFF
```

`D0 03` at `$FB80` lands at `$FB85`. `F0 30` at `$C225` lands at `$C257`. Do this for every branch in a routine before describing what it does.

## FCEUX

There is no verbose switch. The runs were a normal FCEUX 2.6.6 window, sound off, with a Lua script doing the logging:

```
fceux --no-config 1 --sound 0 --fullscreen 0 --xscale 1 --yscale 1 --loadlua /tmp/watch.lua /tmp/title-fade.nes
```

Boot a copy under `/tmp`. Leave `base.nes` and `base_edited.nes` alone; the project save is what writes the edited ROM.

`emu.speedmode("maximum")` runs the frames as fast as the machine allows. `print()` from the script does not show up in the terminal. Write a log file and flush it. `emu.exit()` closes the window when the script is done.

`emu.frameadvance()` yields. Wrapping the frame loop in `pcall` fails with "attempt to yield across metamethod/C-call boundary", and the script stops on the first frame. Keep the loop at the top level of the script.

What the script can see:

| Call | What it returns |
|---|---|
| `memory.readbyte(addr)` | CPU RAM. Title mode is `$18`, substate `$19`, fade index `$40`, delay `$41`, held buttons `$F5`. |
| `ppu.readbyte(0x3F00 + i)` | Palette on screen, 32 bytes. This is the check for "did the picture actually change". |
| `memory.readbyte(0x0700 + i)` | Upload buffer. It can hold the next palette before the screen does, and it can hold bytes the NMI will never send. |
| `memory.registerexec(cpu, fn)` | Runs `fn` when that instruction executes. Used to confirm `$FB95` ran, and to read `$40` / `$21` at that moment. |
| `memory.getregister("PC")` | On a write hook, this is the instruction after the store. |
| `joypad.set(1, {select = true})` | Held for that frame. Call it on each frame the button should stay down. |

A comparison that settled the title fade: one run with no input until substate `$19` becomes 1, one run that presses Select while `$40` is still 3–5. Log `ppu.readbyte` for `$3F00`–`$3F1F` a few frames later. The two palettes matched only after the stub both opened an upload (`JSR $CAC5`) and overwrote it with fade frame 1.

Sprite checks use OAM at `$0200`, four bytes per sprite: Y, tile, attribute, X. Attribute bits 0–1 are the palette, bit 5 is priority, bit 6 flips horizontally, bit 7 flips vertically. Sprites are 8×16, so an even tile also draws the next odd tile. Scan OAM each frame for the tile ids in question and record the attribute. Stored metasprite bytes are the palette only when the draw routine does not force one. An `ORA` with bit 2 set replaces those bits; changing the metasprite attribute alone leaves the on-screen sprite alone. That is how the bullet palette was separated from the metasprite bytes.

Nametable uploads are easier through an FCEUX PPU-write breakpoint than through this Lua loop. See [finding_nametable_pointers.md](finding_nametable_pointers.md).

## Project patches and text

`romPatches` in `base.lua` store file offsets, the same numbers as the hex dumps above. A range is `addresses.from` / `addresses.to` inclusive. A scattered patch is a list of addresses. The value count has to equal the byte count. Load the project in Lua and reject any two ranges that overlap before adding a patch:

```lua
local t = assert(loadfile("base.lua"))()
-- walk t.romPatches, collect {from, to, index}, sort by from
```

Some older entries do not use an `addresses` field. Skip those rather than treating a missing field as an overlap.

Text is not a `romPatch`. Each text layer keeps a zlib blob (`kind = "byte_blob"`, `textEncoding = "base64"`). Decompress with zlib wbits 15. If `data` is several quoted chunks, concatenate those chunks and nothing else; extra quote characters produce "unknown compression method".

```python
import base64, zlib
raw = zlib.decompress(base64.b64decode(joined), 15)
```

The decompressed bytes should match `base_edited.nes` at `relocateTo` or `textRomAddress`. The editor writes them on save. Loading applies `romPatches` only, so a project whose text layers were dropped will save `$FF` back over the strings.

After editing `base.lua`, recompress `base.ppux` or the editor will keep loading the old project. The helper used for that reads the raw Lua, `love.data.compress` with zlib, writes `base.ppux`, and checks that decompressing returns the same bytes. It lives at `/tmp/ppux-compress` and is run with `love /tmp/ppux-compress`.

The text-layer loader is on the editor's `develop` branch. A checkout of `main` skips `kind = "text"` when it builds PPU frames, and a save from that checkout removes the layers from `base.lua` and blanks the ROM slots. Confirm the branch before treating missing glyphs as a codec or ROM-corruption problem.

## When the Lua and the ROM disagree

The private repo history is the other copy of the truth. `git log` and `git diff` between the last commit that still had the text layers and the commit that dropped them showed the string bytes, not a codec change. Diff `base_edited.nes` across those commits the same way as the two-file diff above. A blob that decompresses to the old ROM bytes is intact even if the current ROM slot is `$FF`.
