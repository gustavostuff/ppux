# Title fade stops when Select is pressed early

The title nametable fades from black to the full title palette. Pressing Select before that fade finishes freezes the picture on whatever step was on screen. Start does the same thing during this fade. Once the fade has finished, Select only cycles the 1-player / 2-player choice and does not touch the palette.

This started with the title-fade patches (romPatches 75 and 76). The button path itself is unchanged from `base.nes`.

The title mode lives in the fixed bank, CPU `$C000`. File offset is `0x1C010 + (cpu - $C000)`. The fade routine lives in the bank mapped at `$8000` while the title runs. File offset for that bank is `0x10010 + (cpu - $8000)`.

## What the fade does

Mode `$18` is the title. `$C000` calls `$C21E` on every frame while `$18` is 1 or 2, then dispatches through the table after `JSR $C6F2`.

Entering the title stores 7 in `$40` and starts the fade (`LDA #$07` / `JSR $FA82`, which jumps to `$91D9`). `$40` is the frame index. The step routine is `$91E0`, called with A = 0 so the index counts down. `$41` is the delay. After the first step it reloads to 8, so each later step holds for 8 frames.

The pointer table is `$922E` (file `0x01123E`). Each entry is one palette:

| `$40` | Pointer | Role |
|---:|---|---|
| 7 | `$9241` | Darkest step. The fade starts here. |
| 6 | `$9259` | Dark step |
| 5 | `$9271` | Dark step |
| 4 | `$9289` | Mid step |
| 3 | `$92A1` | Mid step |
| 2 | `$92B9` | Near full |
| 1 | `$92D1` | Full custom title palette. This is the frame the fade is supposed to leave up. |
| 0 | `$9240` | Sentinel. The first byte is `$FF`. This is not a palette. |

`$91E0` reads the palette for the current index. A first byte of `$FF` means the fade is over: `SEC` / `RTS`, and the palette bytes are not copied. Any other first byte is copied into the PPU buffer at `$06DF`, and the index moves one step toward 0.

The title state machine treats carry set as "fade finished". It then calls `$C26C` (sound `$3F`) and increments substate `$19`. Substate 0 is the fade-in. Substate 1 is the title sitting on screen.

## What Select does during the fade

`$F5` is the held joypad. Bit 4 is Start. Bit 5 is Select.

`$C21E` (file `0x01E22E`) runs before the fade step on title frames:

```
$C221  A5 F5     LDA $F5
$C223  29 30     AND #$30        ; Start or Select
$C225  F0 30     BEQ $C257       ; neither: return
$C22A  A6 18     LDX $18
$C22C  E0 01     CPX #$01
$C22E  D0 28     BNE $C258       ; some other mode: leave the title
$C230  A6 19     LDX $19
$C232  F0 30     BEQ $C264       ; substate 0, fade still running
$C237  29 20     AND #$20        ; substate 1: Select cycles $22
```

`$C264` (file `0x01E274`) is the early-out:

```
$C264  A0 00     LDY #$00
$C266  84 40     STY $40         ; index = sentinel
$C268  C8        INY
$C269  84 41     STY $41         ; fire on the next step
$C26B  60        RTS
```

The same frame then calls `$91E0`. `$40` is already 0, so the step hits the `$FF` sentinel, returns carry set, and the title advances to substate 1. The fade will not take another step.

After that, Select takes the bit-5 branch at `$C237` and only wraps `$22` between 0 and 1. That path does not write the palette.

## Why the picture stays dim

Stock `$91EA` uploaded the fixed title palette on every step, including the sentinel:

```
$91EA  A9 06     LDA #$06
$91ED  20 C5 CA  JSR $CAC5       ; file 0x0111FA, palette set 6
```

`$CAC5` writes that set into the PPU buffer. On a normal step the fade immediately overwrites those bytes with the dim frame, so the upload is invisible. On the sentinel step nothing is copied afterwards, so palette set 6 is what remains. Forcing `$40` to 0 from `$C264` used that same exit, and the screen snapped to the full title palette.

Patch 75 replaced those five bytes with `JSR $FB6C` / `NOP` / `NOP`. Patch 76 is the cave at `$FB6C` (file `0x01FB7C`):

```
$FB6C  A5 40     LDA $40
$FB6E  0A        ASL A
$FB6F  A8        TAY
$FB70  B9 2E 92  LDA $922E,Y
$FB73  85 00     STA $00
$FB75  B9 2F 92  LDA $922F,Y
$FB78  85 01     STA $01
$FB7A  A0 00     LDY #$00
$FB7C  B1 00     LDA ($00),Y
$FB7E  C9 FF     CMP #$FF
$FB80  D0 04     BNE $FB86
$FB82  68        PLA
$FB83  68        PLA             ; drop the return into $91E0
$FB84  38        SEC
$FB85  60        RTS             ; back to the title loop, palette untouched
$FB86  A9 06     LDA #$06
$FB88  20 C5 CA  JSR $CAC5
$FB8B  60        RTS
```

A normal last step still copies the palette at index 1 (`$92D1`) and only then lands on the sentinel. Skipping `$CAC5` there is what keeps that custom palette on screen. Palette set 6 would replace it.

The Select path never runs that last copy. It sets the index straight to the sentinel while an earlier step is still in the buffer. The cave sees `$FF`, skips `$CAC5`, and returns. The buffer keeps the step that was already showing.

Pressing Select on the frame that is already index 1 leaves the full palette up, because that copy has happened. Pressing it on any darker step freezes that darker step.

## Fix

Patch 76 still detects the `$FF` frame and jumps to `$FB95` (patch 83, file `0x01FBA5`). Copying frame 1 by itself does not reach the screen: `$9213` only overwrites color bytes inside a PPU entry that `$CAC5` just opened. The stub does both. It calls `$CAC5` with set 6, then points `$00` at fade frame 1 (`$9230`, the palette at `$92D1`), calls `$9213`, and returns carry set.

The set-6 bytes are overwritten before the NMI uploads the buffer, so the custom final colors stay. An early Select or Start takes that path on the same frame the fade is declared finished. The medal routine at `$FB8C` is left where it was.
