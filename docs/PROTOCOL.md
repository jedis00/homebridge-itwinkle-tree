# iTwinkle 00684 50L Tree - Bluetooth Protocol Reference

"Tested" means confirmed on the tree.

## Link

- Bluetooth Classic, serial port profile (SPP) on RFCOMM channel 6. On Windows it appears as an outgoing COM port.
- The app uses External Accessory protocol `com.kywooinno.itwinklelight50` (iOS only).
- Connecting takes a few seconds. An idle link can drop; reconnecting works.
- On Linux, opening the RFCOMM device while the tree is powered off blocks indefinitely (tested for 90 s). The plugin opens it in a separate process that it kills after 10 s.
- Two frames that arrive close together: the tree acts on only one. Keep at least 0.5 s between frames (tested failure at a few milliseconds).

## Frame format

Every command is exactly 10 bytes:

```
FF <cmd> v1 v2 v3 v4 v5 v6 v7 v8
```

- `FF` only ever starts a frame. No value byte may be `FF`.
- Color channels: 0 to 15 (`00` to `0F`), sent in the order blue, green, red.
- Brightness: 1 to 254 (`01` to `FE`).
- Unused values are `00`.

## Solid color and dimmer

| Action | Frame | Notes | Tested |
|---|---|---|---|
| Set solid color and save | `FF 28 FE <b> <g> <r> 00 00 00 00` | Color wheel on release | Yes |
| Preview solid color | `FF 18 FE <b> <g> <r> 00 00 00 00` | Color wheel while dragging. Looks the same as `FF 28` and holds after disconnect | Yes |
| Dimmer | `FF 04 <1-254> 00 00 00 00 00 00 00` | Slider value x 254, never below 1 | Yes |
| Off (our own) | `FF 28 FE 00 00 00 00 00 00 00` | Not in the app; all channels zero | Yes |

## Patterns

Order matches the app's Pattern screen for this tree.

| # | Pattern | Frame | Takes a color | Tested |
|---|---|---|---|---|
| 0 | Fade In / Fade Out | `FF 21 00 00 00 00 00 00 00 00` | Yes | Yes |
| 1 | Random Cascading | `FF 22 FE 0F 00 00 00 00 00 00` | Yes | Yes (blinks downward in columns) |
| 2 | Circular Wave | `FF 23 00 00 00 00 00 00 00 00` | No | Yes |
| 3 | Tip-2-Toe Wave | `FF 24 00 00 00 00 00 00 00 00` | No | Yes (sweeps up then down, changing colors) |
| 4 | Random Sparkling | `FF 25 FE 0F 00 00 00 00 00 00` | Yes | Yes |
| 5 | 3-light Rainbow Chasing | `FF 26 00 00 00 00 00 00 00 00` | No | Yes |
| 6 | Steady | `FF 28 FE 0F 0F 0F 00 00 00 00` | Yes | Yes |
| 7 | Multi-Function | `FF 27 00 00 00 00 00 00 00 00` | No | Yes (appears to cycle through effects) |

- After Random Cascading and Random Sparkling, the app waits 0.5 s and sends blue: `FF 01 FE 0F 00 00 00 00 00 00`.
- Better than the app: these two patterns accept the color in the pattern frame itself, `FF 25 FE <b> <g> <r> 00 00 00 00`, and start in that color with no blue first. Tested for Sparkling (red); used for Cascading too (green, worked).
- The color buttons only show for patterns 0, 1, 4 and 6 (app bit mask `0x53`).

## Single bulb (hidden test panel)

```
FF 06 <position> FE <b> <g> <r> 00 00 00
```

- 50 bulbs. Position `00` is the bottom of the tree, `31` (49) the top. `tree.ps1` numbers them 1 to 50.
- Each bulb holds its color independently of the others. Tested.
- Black (`00 00 00`) turns a bulb off. Tested.
- Positions `32` (50) and above are not bulbs; sending them turned other bulbs off in testing. Avoid.
- Speed: bulb frames can follow each other 20 ms apart with none dropped (all 50 in about 1 s). 15 ms and 5 ms dropped bulbs. Tested.
- After a solid color or `off` (`FF 28`), wait about 1 s before the first bulb frame; at 0.5 s the first bulb was sometimes dropped. Tested.

## Pattern color

```
FF 01 <level> <b> <g> <r> 00 00 00 00
```

- `<level>` is `FE`, or `00` while Fade In / Fade Out is the active pattern.
- Holds after the connection closes. Tested.

| Button | b g r |
|---|---|
| Blue | `0F 00 00` |
| Green | `00 0F 00` |
| Red | `00 00 0F` |
| Teal | `0F 0F 00` |
| Yellow | `00 0F 0F` |
| Purple | `0F 00 0F` |
| White | `0F 0F 0F` |
| Pattern's own colors (likely) | `00 00 00` |

## Music (tree speaker)

The tree stores the songs and runs its own light show for each. A single song loops until another command arrives. Any color or pattern command stops the music.

| Action | Frame | Tested |
|---|---|---|
| Carol of the Bells | `FF D1 00 00 00 00 00 00 00 00` | Yes |
| Deck the Halls | `FF D2 00 00 00 00 00 00 00 00` | No |
| Ding Dong Merrily On High | `FF D3 00 00 00 00 00 00 00 00` | No |
| Hark! The Herald Angels Sing | `FF D4 00 00 00 00 00 00 00 00` | No |
| Jingle Bells | `FF D5 00 00 00 00 00 00 00 00` | Yes |
| O Christmas Tree | `FF D6 00 00 00 00 00 00 00 00` | No |
| We Wish You A Merry Christmas | `FF D7 00 00 00 00 00 00 00 00` | No |
| Christmas Compilation #1 (all, starting with Carol) | `FF DF 00 00 00 00 00 00 00 00` | Yes |
| Pause (also the app's Stop) | `FF DD 00 00 00 00 00 00 00 00` | Yes |
| Resume | `FF DE 00 00 00 00 00 00 00 00` | Yes |
| Volume 0 to 30 | `FF DC <00-1E> 00 00 00 00 00 00 00` | Yes |

The app sends volume twice, 1 s apart.

## Tap Me effects

Button images in the app are named after these codes (`tap_btn_0x1b_normal` and so on).

| Effect | Frame |
|---|---|
| Rainbow spin reverse | `FF 1B 00 00 00 00 00 00 00 00` |
| Blue/yellow spin reverse | `FF 1C 05 00 00 00 00 00 00 00` |
| Sparkle burst | `FF 1E 04 00 00 00 00 00 00 00` |
| Red/green spin | `FF 10 00 00 00 00 00 00 00 00` |
| Blue/yellow spin | `FF 11 00 00 00 00 00 00 00 00` |
| Rainbow spin | `FF 12 00 00 00 00 00 00 00 00` |
| Up/down | `FF 13 18 00 00 00 00 00 00 00` (visible sweep) |
| Rise | `FF 14 00 00 00 00 00 00 00 00` |
| Fall | `FF 15 00 00 00 00 00 00 00 00` |
| Sparkle | `FF 16 00 00 00 00 00 00 00 00` |
| Burst | `FF 19 00 00 00 00 00 00 00 00` |
| Spiral | `FF 30 00 00 00 00 00 00 00 00` |
| Shake phone or touch the Tap Me screen | `FF 13 00 00 00 00 00 00 00 00` |

`FF 13 xx` sweeps the bulbs to a new color. The direction alternates with each command: up, then down, then up. Tested: `18` gives a visible sweep; `00` and `04` look like a plain color change (likely the same sweep, too fast to see). The new color differs each time. The value is likely the sweep speed.

## Voice mode (phone side, not implemented)

| Phase | Trigger | Frame |
|---|---|---|
| Recording | Each burst of sound above the microphone threshold | `FF 30 00 00 00 00 00 00 00 00` |
| Playback, one voice | Every 30th audio callback | `FF 14 00 00 00 00 00 00 00 00` |
| Playback, other voice | Every 6th audio callback | `FF 17 00 00 00 00 00 00 00 00` |

## Hidden test panel

Developer buttons in the app (`fun0x01` to `fun0x32`). Paste the Hex value into `tree.ps1 raw -Hex "..."`. Effects on this tree are unknown until tested. Note that `fun0x01` actually sends `FF 33`.

| Button | Hex |
|---|---|
| fun0x01 | `FF 33 00 00 0F 00 00 00 00 00` |
| fun0x02 | `FF 02 00 0F 00 00 00 0F 00 00` |
| fun0x03 | `FF 03 03 0F 0F 0F 00 00 00 00` |
| fun0x04 | `FF 04 03 01 00 00 00 00 00 00` |
| fun0x05 | `FF 05 05 0F 0F 0F 00 00 00 00` |
| fun0x06 | `FF 06 31 FE 0F 0F 0F 00 00 00` (top bulb white; see Single bulb) |
| fun0x07 | `FF 07 0F 0F 0F 00 00 00 00 00` |
| fun0x08 | `FF 08 0F 0F 0F 00 00 00 00 00` |
| fun0x09 | `FF 09 10 0F 00 00 00 00 00 00` |
| fun0x0A | `FF 0A 10 00 0F 00 00 00 00 00` |
| fun0x0B | `FF 0B 0F 0F 0F 00 00 00 00 00` |
| fun0x0C | `FF 0C 0F 0F 0F 00 00 00 00 00` |
| fun0x0D | `FF 0D 0F 00 00 00 00 00 00 00` |
| fun0x0E | `FF 0E 00 00 00 00 00 00 00 00` |
| fun0x0F | `FF 0F 00 00 00 00 00 00 00 00` |
| fun0x10 | `FF 10 00 00 00 00 00 00 00 00` |
| fun0x11 | `FF 11 10 00 00 00 00 00 00 00` |
| fun0x12 | `FF 12 00 00 00 00 00 00 00 00` |
| fun0x13 | `FF 13 10 00 00 00 00 00 00 00` |
| fun0x14 | `FF 14 00 00 00 00 00 00 00 00` |
| fun0x15 | `FF 15 00 00 00 00 00 00 00 00` |
| fun0x16 | `FF 16 00 00 00 00 00 00 00 00` |
| fun0x17 | `FF 17 00 00 00 00 00 00 00 00` |
| fun0x18 | `FF 18 FE 0F 0F 0F 00 00 00 00` |
| fun0x19 | `FF 19 00 00 00 00 00 00 00 00` |
| fun0x1A | `FF 1A 07 00 0D 0F 00 00 00 00` (the app uses a random 00 to 0F as the first value) |
| fun0x1B | `FF 1B 00 00 00 00 00 00 00 00` |
| fun0x1C | `FF 1C 10 00 00 00 00 00 00 00` |
| fun0x1D | `FF 1D 10 00 00 00 00 00 00 00` |
| fun0x1E | `FF 1E 04 00 00 00 00 00 00 00` |
| fun0x1F | `FF 1F 00 00 00 00 00 00 00 00` |
| fun0x29 | `FF 29 00 00 00 00 00 00 00 00` |
| fun0x30 | `FF 30 00 00 00 00 00 00 00 00` |
| fun0x31 | `FF 31 00 00 00 00 00 00 00 00` |
| fun0x32 | `FF 32 00 00 00 00 00 00 00 00` |

## Not used by this tree

- The app's bundled MP3s and their cue tables (timestamped effect codes) drive the light show only for products without a speaker.
- The 1, 2 and 3 byte command formats and the `Open` / `Close` strings are for the other iTwinkle products.
- Halloween owl, pumpkin and witch buttons are for the Halloween product only.

## Implementation

The Homebridge plugin in this repository implements this protocol; see the README for setup. Timing rules it enforces, all from testing on the tree:

- 0.5 s minimum between normal commands.
- 1 s after a solid color before the first single bulb frame, and 1 s after a stream of bulb (06) or preview (18) frames before a normal command.
- Single bulb frames 20 to 35 ms apart (35 ms default; long continuous streams dropped bulbs at 20 ms).
