# Stage-clear text: click, letter gap, fade wait

These notes are for the Contra hack ROM (`contra_be_v_02`). The stage-clear writer lives in PRG bank 4, mapped at CPU `$8000`. File offset of a CPU address in that bank is `0x10010 + (cpu - 0x8000)`. The same bytes are in `base.nes` and `base_edited.nes`.

The routine runs once per frame from the cutscene state machine. One call prints at most one glyph.

## Sound on each visible letter

A glyph is queued as a one-byte PPU write. If that byte is `$00`, the click is skipped. `$00` is the space tile, and the newline command `$F0 $00` also stores `$00`, so blank cells are silent. Any other tile plays sound effect `$10`.

```
$A1A0  F0 05     BEQ skip        ; tile byte is $00
$A1A2  A9 10     LDA #$10        ; effect id
$A1A4  20 BC F9  JSR $F9BC
```

The id byte is file `0x0121B3`. `$F9BC` (fixed bank) switches in the sound driver and calls `$87A2` with that id in A. The bank value written there is `$12`; the VRC register keeps the low nibble, so the driver is PRG bank 2.

Effect `$10` is the 3-byte record `14 37 8B` at CPU `$8950`, file `0x004960`. That points at the script at CPU `$8B37`, file `0x004B47`:

```
26 30 10 B9 30 B0 F8 10 B0 FF
```

`$FF` ends the script. The volume shape for this click is the envelope at CPU `$9B6D`, file `0x005B7D`:

```
05 04 03 02 01 01 00 00 00 00 00 00 01 01 01 01 01 01 FF
```

Each byte below `$FE` is a square volume, 0 silent through 15 loud. This click peaks at 5 and falls to 0. Lower those leading bytes to make the same click quieter. `$FF` ends the envelope.

To change the pitch of this click, edit the note bytes in the script at file `0x004B47`. The low nibble is the pitch index (`6` in `$26`, `0` in `$30`, `9` in `$B9`). The driver turns that index into the square period written to `$4002` / `$4003`. A larger period is a lower note.

To use a different effect entirely, change the `$10` at file `0x0121B3` to another id. Ids are 3-byte records packed at CPU `$8920` (file `0x004930`): channel, script low, script high. The typing call is the only place that id is tied to a glyph.

## Time between letters

`$A165` counts down `$47` once per frame. When it hits 0, one glyph is printed and `$47` is reloaded.

```
$A165  C6 47     DEC $47
$A167  D0 69     BNE return
$A169  A9 06     LDA #$06
$A16B  85 47     STA $47
```

The reload is file `0x01217A`. Six frames is 0.1 seconds on NTSC (60 fps). Raise it to slow the typing down.

A newline then overwrites that reload. After `$F0`, `$A1CE` does `LDA #$10; STA $47` (file `0x0121DF`), so the first glyph of the next line waits 16 frames instead of 6.

The first glyph of the whole message waits longer than that. The cursor setup stores the nametable page into `$47` as well as into the pointer high byte:

```
$A050  A9 22     LDA #$22        ; page, currently row 20
$A052  85 49     STA $49
$A054  85 4B     STA $4B
$A056  A0 00     LDY #$00
$A058  84 46     STY $46
$A059  C8        INY
$A05A  85 47     STA $47         ; A is still $22
```

So the current row-20 origin waits `$22` frames (34 frames) before the first letter. Moving the text to another row changes this wait, because it is the page byte and not its own constant.

## Wait before the fade to black

When the stream hits `$FF`, the typing state loads a frame count and advances:

```
$A07B  A9 60     LDA #$60
$A07D  4C FE 9E  JMP $9EFE       ; STA $2A, then INC $2D
```

That immediate is file `0x01208B`. `$60` is 96 frames, 1.6 seconds on NTSC. The text stays on screen for that long. State 9 (`$A080`) decrements `$2A` each frame and only then moves on to the fade.

The fade itself is `$A37A`, called every frame from state 11. It darkens the palette RAM mirror at `$07C0`–`$07DF` (32 bytes, background then sprites) and asks the vblank routine to copy that mirror to the PPU.

The upload is at `$CC13`:

```
$CC13  A5 FF     LDA $FF
$CC15  29 18     AND #$18
$CC17  8D 00 20  STA $2000
$CC1A  A9 3F     LDA #$3F
$CC1C  8D 06 20  STA $2006
$CC1F  A9 00     LDA #$00
$CC21  8D 06 20  STA $2006       ; PPU $3F00
$CC24  A8        TAY
$CC25  B9 C0 07  LDA $07C0,Y
$CC28  8D 07 20  STA $2007
$CC2B  C8        INY
$CC2C  CA        DEX
$CC2D  D0 F6     BNE $CC25
```

`$3F00`–`$3F1F` are the palettes currently on screen. The fade does not switch to a different PPU address. It rewrites these same 32 bytes, then the copy above sends them again.

`$A391` calls `$CEE3` with A = `$20`, which sets the upload length to 32 bytes. Each fade step waits `$08` frames (file `0x012391`, the immediate at `$A381`) and then pulls the brightness of every non-black color down one row: `$30`, `$20`, `$10`, `$00`. The last step writes `$0F` (black) into the mirror. The step list is the byte pairs at `$A3D9`:

```
FF FF   00 0F   00 00   00 10   00 20   00 30   FF
```

The index starts at 5 (`LDA #$05` at `$A371`, file `0x012382`) and counts down. `$FF` ends the fade.

After the fade, `$A094` loads `$40` into `$2A` (64 frames, about 1.1 seconds). That hold is black, after the fade, not the wait before it.
