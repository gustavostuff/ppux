NOTE: Most of this doc is AI-generated, except the last part.

# Contra ROM notes

Notes on the Contra hack ROM (`contra_be_v_02`). The same bytes are in `base.nes` and `base_edited.nes`.

Stage-clear text and the intro state machine live in PRG bank 4, mapped at CPU `$8000`. File offset is `0x10010 + (cpu - 0x8000)`.

The sound driver lives in the bank with file base `0x4010`, mapped at CPU `$8000` while it runs. File offset is `0x4010 + (cpu - 0x8000)`.

## Stage-clear text: click, letter gap, fade wait

The writer runs once per frame from the cutscene state machine. One call prints at most one glyph.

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

## Intro music

The meteorite, red falcon, and bioengineered-girls screens share one song. The meteorite setup starts it once and then enters the intro state machine:

```
$9393  A9 43     LDA #$43        ; file 0x0113A3
$9395  20 BC F9  JSR $F9BC
$9398  4C A0 97  JMP $97A0
```

`$F9BC` is the same dispatcher as the typing click. Nothing in the three screens calls `$43` again. The meteor crash is a different id, `$31`, from `$93EE`. The intro printer's click is `$0E`.

Id `$43` is the 3-byte record `10 EF 99` at file `0x0049F9`. Records are packed at CPU `$8920`, as with the typing click. The low 3 bits of the first byte are the channel. Bits 3–4 are how many extra records follow, so `$10` starts this record plus the next two:

```
$43  10 EF 99   square 1, script $99EF
$44  01 61 9A   square 2, script $9A61
$45  02 E2 9A   triangle, script $9AE2
```

`$44` and `$45` are the other two voices of this song. Each voice runs on its own until `$FF`, which clears that channel. Square 2 is the last to finish, at 3,780 frames (63 seconds on NTSC). Square 1 ends at 3,670 and the triangle at 3,600. After that the song is silent.

The repeats are inside the score. `$FD lo hi` calls a phrase, and `$FF` returns from it. `$FE count lo hi` plays the bytes from that address through the `$FE` itself, `count` times, then continues. The counter is `$0148` on that channel. The handler increments it, compares it to `count`, and jumps back while it is still below. An equal count clears the counter and skips the `$FE`. A count of `$00` never matches, so that loop keeps going.

Square 1 and square 2 both call the phrase at `$99B9` three times in a row (`FD B9 99` at `$99F5`, `$99F8`, `$99FB` on square 1, and at `$9A65`, `$9A68`, `$9A6B` on square 2). The phrase is four sections, each ending in `FE 04`:

```
$99C3  FE 04 B9 99
$99D1  FE 04 C7 99
$99DF  FE 04 D5 99
$99EA  FE 04 E3 99
$99EE  FF
```

Each section is six notes played 4 times. The opening `$DA` on the caller stores length `$0A`, and these notes all have a low nibble of 0, so each note waits 10 frames. One call of the phrase is 960 frames, 16 seconds. Three calls are 48 seconds.

After the third call, each square plays a short ending of two more `FE 04` loops and then stops. Square 1's ending loops are `FE 04 FE 99` at `$9A08` and `FE 04 0C 9A` at `$9A16`, and its `$FF` is at `$9A60`. Square 2's `$FF` is at `$9AE1`. The triangle loops one section with `FE 03` and ends at `$9B20`. Those `$FF` bytes sit directly against the next voice, so replacing one with a longer loop opcode overwrites the following script.

The score ends when each voice reaches `$FF`. Zero-page `$43` is the intro state machine's frame countdown for the meteor steps and the pauses, and the intro printer also uses it as the gap between glyphs (`LDA #$08` at `$9802`, file `0x011812`). The song keeps its own counter at `$0148`. A longer glyph gap makes the bioengineered-girls screen keep typing after the voices have already reached `$FF`. The three phrase calls are consecutive bytes in the score, and advancing to the next picture leaves them alone.

## Pattern tiles $52 $54 $56 $60 $62, and $61

Sprites are 8x16, so $54/$56/$60/$62 also draw $55/$57/$61/$63. There is no separate OAM byte for $55, $57, or $63. Clearing only these attribute bytes did not recolor the flying bullet, because that update forces its own palette. The bytes are the palette for every other draw of the same frames.

This bank is the gameplay sprite bank, file base `0x8010`, CPU `$8000` while those sprites are drawn. File offset is `0x8010 + (cpu - $8000)`. That is not the stage-clear text bank.

Metasprite ids `$35`–`$3A` store these tiles. The original attribute was palette 02, with the flip bits in the same byte (`$42`, `$82`, `$C2`). The palette bits are now 00 (`$00`, `$40`, `$80`, `$C0`).

```
$35  $9862  file 0x009872   tiles $54 $56 at 0x009875, 0x009879, 0x00988D, 0x009891
$36  $9883  file 0x009893   tiles $56 $52 $54 at 0x009896, 0x00989E, 0x0098A2, 0x0098A6
$37  $9898  file 0x0098A8   tile $52 at 0x0098AB
$39  $98BA  file 0x0098CA   tiles $60 $62 at 0x0098CD through 0x0098E9, every 4th byte
```

The other direct write is tile `$61` with the palette in the instruction, not in a metasprite. It runs from `$91F8` only when `$30` is 4:

```
$9206  A9 61     LDA #$61        ; file 0x009216
$9208  9D 01 02  STA $0201,X
$920B  A9 00     LDA #$00        ; immediate at file 0x00921C, was $02
$920D  9D 02 02  STA $0202,X
```

Those same frames are not only the flying bullet. Anything that draws them without forcing a palette uses the attribute stored here. The low two bits of each of those bytes are now 00. Flip bits are unchanged. Tiles $58, $5A, $5C, $5E, $64, and $66 are the other pieces of frames $35–$3A, so they follow. The direct tile $61 write below is 00 as well.

The bullet update still replaces that stored palette. Bit 2 of the object attribute forces one palette onto every piece:

```
$E69B  BD 58 03  LDA $0358,X     ; file 0x01E6AB, bullet index, object slot + $0A
$E69E  29 FC     AND #$FC
$E6A0  09 04     ORA #$04        ; file 0x01E6B1. Was $06. Bit 2 still forces the palette
$E6A3  9D 58 03  STA $0358,X
```

`$06` there is a different byte from player 2's `$A54E`. The bullet frames are metasprite ids `$35`–`$3A` (lists at `$E75C`). `$04` in that same `ORA` keeps the force bit and selects palette 00. Frames `$38` and `$3A` are the same bullet, so they follow it too.


Pending (My own notes):

[4:35 PM, 12/15/2026] Gus: First boss bullets = blue
[4:39 PM, 12/15/2026] Gus: Fire (F) balls = blue
[4:40 PM, 12/15/2026] Gus: Alien queen fire balls = blue
[4:46 PM, 12/15/2026] Gus: 3-color enemy has gray, red and purple (guy with big turret/shield)
[4:47 PM, 12/15/2026] Gus: Laser weapon (L) is blue
[4:49 PM, 12/15/2026] Gus: Gordea has wrong colors.
[4:50 PM, 12/15/2026] Gus: Stage 7 wheeled cart has wrong-ish color
[4:55 PM, 12/15/2026] Gus: Explosions at the Helicopter scene are green.