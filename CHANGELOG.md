# Changelog

## 1.0.3

- README: Verified by Homebridge badge. No code changes.

## 1.0.2

- Fix: a connection attempt to a tree that was powered off could hang forever, so every later command waited behind it and Homebridge had to kill the child bridge on restart. This happened when a HomeKit group turned the smart plug and the Tree Color light off together. The serial device is now opened in a small helper process (link-helper.js) that the plugin kills if the tree does not answer within 10 seconds; the plugin then retries within its 30 second window and shows the controls as off.

## 1.0.1

- Add the supports-hap keyword so Homebridge knows the plugin uses HAP (HomeKit), not Matter.
- Settings schema: mark Name as required with a standard JSON Schema required list, as the Homebridge verification checks expect.

## 1.0.0

First public release.

- Tree Color light: on/off, brightness and any color from the HomeKit color picker.
- 8 built-in patterns as switches. Fade, Cascading, Sparkling and Steady use the light's color; Cascading and Sparkling start directly in it.
- 3 per-bulb animations: Wander, Rainbow Flow and Rainbow Wipe.
- 8 songs stored on the tree as switches, plus a Volume fan whose speed slider sets the speaker volume.
- Holds the Bluetooth connection while in use and releases it after an idle period (configurable).
- Retries for up to 30 s when the tree is still booting (for example powered by a smart plug), and shows the controls as off if it cannot be reached.
- Enforces the tree's timing: 0.5 s between commands, 1 s when switching between per-bulb streams and built-in modes, configurable spacing for per-bulb frames.
- Brightness and volume sliders are debounced; writes time out after 5 s and reconnect.
- Linux only: the tree is reached through a BlueZ RFCOMM serial device such as /dev/rfcomm0.
