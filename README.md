# homebridge-itwinkle-tree

[![verified-by-homebridge](https://img.shields.io/badge/homebridge-verified-blueviolet?color=%23491F59&style=flat)](https://github.com/homebridge/homebridge/wiki/Verified-Plugins)

Control an **iTwinkle Bluetooth Christmas tree** from Apple Home and Siri, through Homebridge.

The tree's own iOS app, iTwinkle Light, has not been updated since 2015 and crashes on modern iPhones whenever Wi-Fi is on. This plugin replaces it: color, brightness, all 8 built-in patterns, the 8 songs stored on the tree, speaker volume, and new per-bulb rainbow animations the original app never had.

Tested with the **iTwinkle 00684 50L Tree** (00680 Series Audio Tree, 50 bulbs with a built-in speaker). Other iTwinkle products use different command formats and are not supported.

## What you get in the Home app

One accessory on its own child bridge, with these controls. The names are chosen so the Home app's alphabetical list keeps each group together.

| Control | Type | What it does |
|---|---|---|
| **Tree Color** | Light | On/off, brightness and any color from the color picker |
| **Tree Lights Fade / Cascading / Circular Wave / Tip-2-Toe / Sparkling / Rainbow Chase / Steady / Multi-Function** | Switches | The tree's 8 built-in patterns. Fade, Cascading, Sparkling and Steady use the Tree Color light's current color |
| **Tree Lights Wander** | Switch | Endless glides between random colors around the color wheel |
| **Tree Lights Rainbow Flow** | Switch | A full rainbow across all 50 bulbs, flowing up the tree |
| **Tree Lights Rainbow Wipe** | Switch | Paints the rainbow bulb by bulb, holds it, fades it out as a wave, then repeats reversed |
| **Tree Music Carol of the Bells / Deck the Halls / Ding Dong Merrily / Hark the Herald / Jingle Bells / O Christmas Tree / We Wish You / Christmas Medley** | Switches | Plays a song stored on the tree, with the tree's own light show. Off pauses |
| **Tree Volume** | Fan | The speed slider is the speaker volume (0 to 100 % maps to the tree's 0 to 30). Off mutes |

Patterns, animations and songs are mutually exclusive: turning one on turns the others off, since the tree does one thing at a time. Choosing a color or turning the light off ends whatever was running.

Siri examples: "Turn on the tree", "Set the tree to blue", "Set the tree to 30 percent", "Turn on Tree Music Jingle Bells".

## How it works

```
iPhone (Home app / Siri)
   |  HomeKit
Homebridge (this plugin, on a child bridge)
   |  writes 10 byte frames to /dev/rfcomm0
Linux host Bluetooth (BlueZ, rfcomm bind)
   |  Bluetooth Classic, Serial Port Profile, RFCOMM channel 6
iTwinkle tree
```

The tree speaks a simple serial protocol over Bluetooth Classic: every command is a 10 byte frame starting with `FF`. Linux exposes the link as a serial device, `/dev/rfcomm0`, and the plugin writes frames to it. No compiled add-ons, no Bluetooth libraries: the plugin only needs read/write access to that device.

The full command reference, with what has been tested on the tree, is in [docs/PROTOCOL.md](docs/PROTOCOL.md).

## Requirements

- **Linux.** The plugin talks to the tree through a BlueZ RFCOMM serial device and uses `stty`; it does not run on macOS or Windows.
- Homebridge 1.8 or later (tested on 2.5.0), Node.js 18 or later (tested on 24).
- The Homebridge machine must be **within Bluetooth range of the tree** and have a Bluetooth Classic adapter with BlueZ. Bluetooth Classic typically reaches about 10 m indoors, so a machine in a neighboring room usually works.
- The tree accepts **one Bluetooth connection at a time**. While this plugin is connected, the old app or another computer cannot connect, and vice versa.

## Setup

### 1. Pair the tree with the Linux host

Install BlueZ if it is not already there, then pair and trust the tree. Its name shows up as something like `00684 50L Tree`.

```bash
apt install bluez
bluetoothctl
```

At the `[bluetooth]#` prompt:

```
power on
scan on
# wait until the tree appears, note its address
pair XX:XX:XX:XX:XX:XX
trust XX:XX:XX:XX:XX:XX
scan off
exit
```

No PIN was needed on the tested tree. Make sure your phone is not connected to the tree while pairing.

### 2. Find the serial channel

```bash
sdptool browse XX:XX:XX:XX:XX:XX | grep -A10 "Serial Port"
```

Look for `Channel:` under "Serial Port". It is **6** on the tested tree. (Channel 3, "Wireless iAP", is the Apple accessory protocol used by the iOS app; do not use it.)

### 3. Create /dev/rfcomm0 at every boot

Create `/etc/systemd/system/rfcomm-tree.service`, with your tree's address and channel:

```ini
[Unit]
Description=Bind the iTwinkle tree's Bluetooth serial port to /dev/rfcomm0
After=bluetooth.service
Requires=bluetooth.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStartPre=/bin/sleep 5
ExecStartPre=/usr/bin/bluetoothctl power on
ExecStart=/usr/bin/rfcomm bind 0 XX:XX:XX:XX:XX:XX 6
ExecStop=/usr/bin/rfcomm release 0

[Install]
WantedBy=multi-user.target
```

Then:

```bash
systemctl daemon-reload
systemctl enable --now rfcomm-tree.service
ls -l /dev/rfcomm0
```

Binding does not connect to the tree; the connection is made when the plugin opens the device.

Quick test from the host, which should turn the tree solid red:

```bash
exec 3>/dev/rfcomm0; sleep 1; printf '\xff\x28\xfe\x00\x00\x0f\x00\x00\x00\x00' >&3; sleep 1; exec 3>&-
```

Run it in `bash`. Minimal shells such as `dash` do not understand `\x` escapes in `printf`.

### 4. Give Homebridge access to the device

`/dev/rfcomm0` belongs to the `dialout` group. Add the Homebridge user to it, then restart the whole service so the process picks up the new group:

```bash
usermod -aG dialout homebridge
systemctl restart homebridge
```

> Restarting Homebridge from its web interface is **not** enough after a group change; restart the service. Otherwise the plugin logs `Permission denied opening /dev/rfcomm0`.

### 5. Install the plugin

From the Homebridge web interface: **Plugins**, search for `homebridge-itwinkle-tree`, install.

Or from the command line, in the Homebridge storage directory, as the Homebridge user:

```bash
npm install homebridge-itwinkle-tree
```

### 6. Configure and pair

1. Open the plugin's settings and save the defaults (or adjust them, see below).
2. Under the plugin's **Bridge Settings**, enable **Child Bridge**. Recommended: it isolates the plugin and makes pairing straightforward.
3. Restart Homebridge.
4. In the Home app, add the child bridge with its QR code or setup code, shown on the Homebridge status page.

The log should show:

```
[Tree] Ready: light, 8 patterns, 3 animations, 8 songs, volume.
```

## Configuration

```json
{
  "platform": "ITwinkleTree",
  "name": "Tree",
  "device": "/dev/rfcomm0",
  "bulbStepMs": 35,
  "idleReleaseMinutes": 5
}
```

| Option | Default | Description |
|---|---|---|
| `name` | `Tree` | Prefix for every control's name in the Home app |
| `device` | `/dev/rfcomm0` | The RFCOMM serial device bound to the tree |
| `bulbStepMs` | `35` | Milliseconds between single-bulb updates in Rainbow Flow and Rainbow Wipe. Raise it (for example to 50) if bulbs are missed; lower it for faster animations |
| `idleReleaseMinutes` | `5` | Release the tree's Bluetooth connection after this many minutes with no commands, so another device can connect |

## Behaviour worth knowing

- **Connection handling.** The plugin connects on the first command (about 2 to 3 seconds), then keeps the connection for `idleReleaseMinutes` after the last command so follow-ups are fast. Animations hold the connection for as long as they run. Releasing does not stop what the tree is showing: patterns, songs and colors keep going.
- **Tree powered by a smart plug.** If the tree has just been switched on, the plugin keeps retrying for up to 30 seconds while it boots, then sends the command. Each connection attempt gives up after 10 seconds, so turning the plug and the tree off together (for example in one HomeKit group) cannot leave the plugin waiting. If the tree cannot be reached at all, the plugin turns its controls off in the Home app instead of showing a state the tree is not in.
- **HomeKit groups.** Turning a HomeKit group on turns every member on. If you group the tree with its smart plug, include only **Tree Color**, not the pattern and song switches.
- **Switching an animation off.** Wander saves the color it was showing, and the Tree Color light updates to that color. Rainbow Flow and Rainbow Wipe turn the tree off and show the light as off.
- **Renaming.** Changing the `name` setting renames the accessory and every control on the next restart. Names you edit yourself in the Home app are kept otherwise.
- **No feedback from the tree.** The tree cannot report what it is doing, so the controls show the last command sent. If the tree is changed by something else, or power-cycles on its own, the controls may not match until the next command.
- **Sliders.** Brightness and volume are sent once the slider stops moving, so dragging does not queue up dozens of commands.
- **Silent light shows.** Drag the Tree Volume slider (a fan speed control, since HomeKit has no volume control for this kind of accessory) to 0, then turn on any Music switch. The tree keeps volume 0 when songs change, so the light show plays without audio.
- **Timing.** The tree drops commands that arrive too close together, so the plugin keeps at least 0.5 s between commands, and 1 s when switching between per-bulb animations and the built-in modes.

## Troubleshooting

| Log message | Cause and fix |
|---|---|
| `Permission denied opening /dev/rfcomm0` | The Homebridge process is not in `dialout`. Add the user to the group and restart the Homebridge **service** |
| `/dev/rfcomm0 does not exist` | `rfcomm-tree.service` is not running. Check `systemctl status rfcomm-tree.service` |
| `Could not connect to the tree` | The tree is off, out of range, or another device (phone, PC) holds its connection |
| Controls missing from the Home app | The plugin is on the main bridge but you only paired child bridges. Enable a child bridge for it and pair that |
| Bulbs missed in the rainbow animations | Raise `bulbStepMs` |

## Optional: Bluetooth hardening on the host

The host only needs Bluetooth Classic and the serial link. On a server it is worth turning off the rest:

- In `/etc/bluetooth/main.conf`, set `ControllerMode = bredr` to disable Bluetooth Low Energy.
- Disable unused BlueZ plugins with a systemd override for `bluetooth.service`, for example `bluetoothd --noplugin=sap,avrcp,a2dp,input,hog,network,midi`.
- Check that the host is neither discoverable nor pairable: `bluetoothctl show`.

## Windows command-line tool

[tools/tree.ps1](tools/tree.ps1) is a PowerShell script that controls the tree from a Windows PC paired with it (the tree appears as an outgoing COM port). It covers everything the plugin does plus test commands: single bulbs, raw frames and an interactive `shell` mode.

```powershell
powershell -ExecutionPolicy Bypass -File .\tree.ps1 shell -Port COM3
```

Run `tree.ps1` with no arguments for the command list.

## License

MIT. See [LICENSE](LICENSE).

Not affiliated with or endorsed by Kywoo Innovation or iTwinkle.
