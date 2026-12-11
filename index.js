'use strict';

// Homebridge platform plugin for the iTwinkle 00684 50L Bluetooth tree.
//
// The host binds the tree's Bluetooth serial port (RFCOMM channel 6) to /dev/rfcomm0 with
// rfcomm bind, and the plugin writes to that device. Every command is one 10 byte frame:
//   FF <cmd> v1 v2 v3 v4 v5 v6 v7 v8
// FF only ever starts a frame, so no value byte may be FF.
// Byte values match the original iTwinkle Light 1.1.9 app and were tested on the tree.

const path = require('path');
const { fork } = require('child_process');

const PLUGIN_NAME = 'homebridge-itwinkle-tree';
const PLATFORM_NAME = 'ITwinkleTree';

// The tree acts on only one of two frames that arrive close together.
const MIN_GAP_MS = 500;
// After a stream of single bulb or preview frames, wait this long before a normal command.
const STREAM_EXIT_GAP_MS = 1000;
// Opening the RFCOMM device connects to the tree, which takes a few seconds.
const CONNECT_SETTLE_MS = 1000;
// A connection normally opens in 2 to 3 s. With the tree powered off the open never returns, so
// give up on an attempt after this long.
const CONNECT_TIMEOUT_MS = 10000;
// When the tree cannot be reached (for example just powered on by a smart outlet and still
// booting), keep retrying the connection this long before giving up.
const CONNECT_RETRY_WINDOW_MS = 30000;
const CONNECT_RETRY_PAUSE_MS = 2000;
// HomeKit sends hue and saturation as separate updates; wait briefly to send one color.
const COLOR_DEBOUNCE_MS = 150;
// Brightness and volume sliders send many updates while dragging; send only the last one.
const SLIDER_DEBOUNCE_MS = 300;
// A write that has not finished after this long means the Bluetooth link has stalled.
const WRITE_TIMEOUT_MS = 5000;

// Patterns in the app's order. Params are the values the app sends after the command byte.
// Colorable patterns are the ones the app shows color buttons for.
// colorInFrame: the pattern command accepts FE blue green red directly, so it starts in the
// chosen color with one frame (tested for Sparkling: no default blue first).
const PATTERNS = [
  { key: 'fade', name: 'Fade', code: 0x21, params: [0x00, 0x00], colorable: true },
  { key: 'cascading', name: 'Cascading', code: 0x22, params: [0xFE, 0x0F], colorable: true, colorInFrame: true },
  { key: 'circular', name: 'Circular Wave', code: 0x23, params: [0x00, 0x00], colorable: false },
  { key: 'tiptoe', name: 'Tip-2-Toe', code: 0x24, params: [0x00, 0x00], colorable: false },
  { key: 'sparkling', name: 'Sparkling', code: 0x25, params: [0xFE, 0x0F], colorable: true, colorInFrame: true },
  { key: 'rainbow', name: 'Rainbow Chase', code: 0x26, params: [0x00, 0x00], colorable: false },
  { key: 'steady', name: 'Steady', code: 0x28, params: [0xFE, 0x0F, 0x0F, 0x0F], colorable: true },
  { key: 'multifunction', name: 'Multi-Function', code: 0x27, params: [0x00, 0x00], colorable: false },
];

// Songs stored on the tree, in the app's order. The compilation plays all of them.
const SONGS = [
  { key: 'song0', name: 'Carol of the Bells', code: 0xD1 },
  { key: 'song1', name: 'Deck the Halls', code: 0xD2 },
  { key: 'song2', name: 'Ding Dong Merrily', code: 0xD3 },
  { key: 'song3', name: 'Hark the Herald', code: 0xD4 },
  { key: 'song4', name: 'Jingle Bells', code: 0xD5 },
  { key: 'song5', name: 'O Christmas Tree', code: 0xD6 },
  { key: 'song6', name: 'We Wish You', code: 0xD7 },
  { key: 'song7', name: 'Christmas Medley', code: 0xDF },
];

const PAUSE_CODE = 0xDD;

const LIGHT_ID = 'light-v2';
const VOLUME_ID = 'volume-v2';

// Custom animations, run by the plugin frame by frame. They sort with the patterns ("Lights").
const ANIMATIONS = [
  { key: 'wander', name: 'Wander' },
  { key: 'rainbowflow', name: 'Rainbow Flow' },
  { key: 'rainbowwipe', name: 'Rainbow Wipe' },
];

// Wander: points per glide and milliseconds between them (40 x 100 ms = 4 s glides).
const GLIDE_STEPS = 40;
const GLIDE_STEP_MS = 100;
// Default spacing between single bulb frames. A 50 bulb burst worked at 20 ms, but long
// continuous streams dropped bulbs, so the default is slower. Set bulbStepMs in the config.
const DEFAULT_BULB_STEP_MS = 35;
// After a solid color the tree needs about 1 s before it accepts the first single bulb frame.
const BULB_MODE_SWITCH_MS = 1000;
// Rainbow Flow: how many bulbs the rainbow moves up per pass (one pass is about 1 s).
const RAINBOW_SHIFT_BULBS = 2;
// Rainbow Wipe: hold the full rainbow this long before fading it out.
const WIPE_HOLD_MS = 3000;
// Rainbow Wipe fade: each bulb steps down through these fractions of its color to off, and the
// next bulb starts one step behind, so the fade travels along the tree as a wave.
const WIPE_FADE_LEVELS = [0.7, 0.45, 0.25, 0.1, 0];

function frame(cmd, values) {
  const buf = Buffer.alloc(10, 0);
  buf[0] = 0xFF;
  buf[1] = cmd;
  (values || []).slice(0, 8).forEach((v, i) => { buf[2 + i] = v & 0xFF; });
  return buf;
}

function clamp(v, lo, hi) {
  return Math.max(lo, Math.min(hi, v));
}

// HomeKit hue (0 to 360) and saturation (0 to 100) at full value, as red, green, blue on 0 to 15.
function hueSatToRgb15(hue, sat) {
  const s = clamp(sat, 0, 100) / 100;
  const h = ((hue % 360) + 360) % 360 / 60;
  const c = s;
  const x = c * (1 - Math.abs((h % 2) - 1));
  let r1 = 0, g1 = 0, b1 = 0;
  if (h < 1) { r1 = c; g1 = x; }
  else if (h < 2) { r1 = x; g1 = c; }
  else if (h < 3) { g1 = c; b1 = x; }
  else if (h < 4) { g1 = x; b1 = c; }
  else if (h < 5) { r1 = x; b1 = c; }
  else { r1 = c; b1 = x; }
  const m = 1 - c;
  return [r1, g1, b1].map((v) => Math.round((v + m) * 15));
}

// Solid color, set and saved: FF 28 FE blue green red
function solidFrame(rgb) {
  return frame(0x28, [0xFE, rgb[2], rgb[1], rgb[0]]);
}

// Pattern color: FF 01 level blue green red. Level is 00 for Fade, FE otherwise.
function patternColorFrame(rgb, level) {
  return frame(0x01, [level, rgb[2], rgb[1], rgb[0]]);
}

// Dimmer: FF 04 level, 1 to 254
function dimFrame(percent) {
  return frame(0x04, [clamp(Math.round(percent / 100 * 254), 1, 254)]);
}

// Color preview, as the app sends while dragging on its color wheel: FF 18 FE blue green red.
// Looks the same as FF 28. Used for Wander's in-between colors.
function previewFrame(rgb) {
  return frame(0x18, [0xFE, rgb[2], rgb[1], rgb[0]]);
}

// One bulb: FF 06 position FE blue green red. Position 0 is the bottom, 49 the top.
function bulbFrame(position, rgb) {
  return frame(0x06, [position, 0xFE, rgb[2], rgb[1], rgb[0]]);
}

// Speaker volume: FF DC level, 0 to 30.
function volumeFrame(level) {
  return frame(0xDC, [clamp(level, 0, 30)]);
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Owns the serial device. Holds the connection while it is in use and releases it after an
// idle period so a PC or phone can connect. Holds it indefinitely while hold() is active
// (for future custom animations). Frames are sent in order with MIN_GAP_MS between them.
class TreeLink {
  constructor(log, device, idleMs) {
    this.log = log;
    this.device = device;
    this.idleMs = idleMs;
    this.helper = null;
    this.connecting = null;
    this.writeId = 0;
    this.opening = null;
    this.queue = Promise.resolve();
    this.lastSend = 0;
    this.idleTimer = null;
    this.holds = 0;
    this.quickFailUntil = 0;
    this.closed = false;
  }

  // Queue frames. Each entry is { frame, waitMs, noGap }. Returns when they are sent.
  send(entries) {
    const run = this.queue.then(() => this._sendNow(entries));
    this.queue = run.catch(() => {});
    return run;
  }

  hold() {
    this.holds++;
    this._clearIdle();
  }

  release() {
    this.holds = Math.max(0, this.holds - 1);
    this._armIdle();
  }

  // Final close on Homebridge shutdown. Later writes fail instead of reconnecting, so a stopping
  // process cannot grab the tree's only connection away from the next one.
  async close() {
    this.closed = true;
    this._clearIdle();
    this._closeHelper();
    // An attempt still waiting for the tree is ended too, so nothing outlives Homebridge.
    if (this.connecting) this.connecting.kill('SIGKILL');
  }

  async _sendNow(entries) {
    this._clearIdle();
    try {
      for (const e of entries) {
        await this._writeWithRetry(e.frame, e.noGap);
        if (e.waitMs) await sleep(e.waitMs);
      }
    } finally {
      this._armIdle();
    }
  }

  async _writeWithRetry(buf, noGap) {
    try {
      await this._write(buf, noGap);
    } catch (err) {
      // A failed connection has already been retried; only retry failed writes on an open link.
      if (err.unreachable !== undefined || this.closed) throw err;
      this.log.warn(`Write failed (${err.code || err.message}). Reconnecting to the tree...`);
      this._closeHelper();
      await this._write(buf, noGap);
    }
  }

  async _write(buf, noGap) {
    await this._ensureOpen();
    const inStream = this.lastCmd === 0x06 || this.lastCmd === 0x18;
    let gap = 0;
    if (!noGap) {
      // Coming out of single bulb (06) or preview (18) streams, the tree needs longer before it
      // accepts a normal command; at 0.5 s a pattern sent right after Rainbow Flow was dropped.
      gap = inStream ? STREAM_EXIT_GAP_MS : MIN_GAP_MS;
    } else if (this.lastCmd !== undefined && !inStream) {
      // A stream frame right after a normal command (for example a brightness change during an
      // animation) still needs the normal gap.
      gap = MIN_GAP_MS;
    }
    const wait = gap - (Date.now() - this.lastSend);
    if (wait > 0) await sleep(wait);
    await this._helperWrite(buf);
    this.lastSend = Date.now();
    this.lastCmd = buf[1];
    this.log.debug(`Sent: ${[...buf].map((b) => b.toString(16).toUpperCase().padStart(2, '0')).join(' ')}`);
  }

  async _ensureOpen() {
    if (this.closed) throw new Error('Link closed (Homebridge is shutting down).');
    if (this.helper !== null) return;
    if (!this.opening) {
      this.opening = this._openWithRetry().finally(() => { this.opening = null; });
    }
    await this.opening;
  }

  // Retries while the tree is unreachable, for up to CONNECT_RETRY_WINDOW_MS. Permission and
  // missing device errors fail at once, since waiting will not fix them.
  async _openWithRetry() {
    const start = Date.now();
    // Right after giving up, commands still in the queue get one quick attempt instead of
    // another full retry window.
    const window = Date.now() < this.quickFailUntil ? 0 : CONNECT_RETRY_WINDOW_MS;
    let attempt = 0;
    for (;;) {
      attempt++;
      if (this.closed) throw new Error('Link closed (Homebridge is shutting down).');
      try {
        await this._open();
        this.quickFailUntil = 0;
        return;
      } catch (err) {
        if (this.closed) throw new Error('Link closed (Homebridge is shutting down).');
        if (err.fatal || Date.now() - start + CONNECT_RETRY_PAUSE_MS > window) {
          if (!err.fatal) this.quickFailUntil = Date.now() + CONNECT_RETRY_WINDOW_MS;
          const e = new Error(err.message);
          e.unreachable = !err.fatal;
          throw e;
        }
        this.log.warn(`Tree not reachable yet (attempt ${attempt}). Retrying in ${CONNECT_RETRY_PAUSE_MS / 1000} s...`);
        await sleep(CONNECT_RETRY_PAUSE_MS);
      }
    }
  }

  // Starts the helper process that opens the device. Waits up to CONNECT_TIMEOUT_MS for it to
  // report the connection, and kills it otherwise, since an open to a powered-off tree never
  // returns.
  async _open() {
    this.log.info(`Connecting to the tree on ${this.device}...`);
    const helper = fork(path.join(__dirname, 'link-helper.js'), [this.device],
      { stdio: ['ignore', 'ignore', 'ignore', 'ipc'] });
    this.connecting = helper;
    helper.on('error', () => {});
    helper.on('exit', () => {
      if (this.helper === helper) this.helper = null;
      if (helper.pending) {
        const p = helper.pending;
        helper.pending = null;
        const e = new Error('connection to the tree was lost');
        e.code = 'ECONNRESET';
        p.reject(e);
      }
    });
    helper.on('message', (msg) => {
      if (msg && msg.type === 'ack' && helper.pending && helper.pending.id === msg.id) {
        const p = helper.pending;
        helper.pending = null;
        if (msg.code) {
          const e = new Error(msg.message || msg.code);
          e.code = msg.code;
          p.reject(e);
        } else {
          p.resolve();
        }
      }
    });

    const result = await new Promise((resolve) => {
      const timer = setTimeout(() => finish({ type: 'timeout' }), CONNECT_TIMEOUT_MS);
      const onMessage = (msg) => {
        if (msg && (msg.type === 'open' || msg.type === 'error')) finish(msg);
      };
      const onExit = () => finish({ type: 'exit' });
      const finish = (r) => {
        clearTimeout(timer);
        if (this.connecting === helper) this.connecting = null;
        helper.off('message', onMessage);
        helper.off('exit', onExit);
        resolve(r);
      };
      helper.on('message', onMessage);
      helper.on('exit', onExit);
    });

    if (result.type !== 'open') {
      helper.kill('SIGKILL');
      if (result.code === 'EACCES') {
        const e = new Error(`Permission denied opening ${this.device}. The homebridge user needs the dialout group, ` +
          'and the Homebridge service must be restarted (systemctl restart homebridge) after adding it.');
        e.fatal = true;
        throw e;
      }
      if (result.code === 'ENOENT') {
        const e = new Error(`${this.device} does not exist. Bind the tree's serial port first ` +
          '(rfcomm bind).');
        e.fatal = true;
        throw e;
      }
      const reason = result.type === 'timeout' ? `no answer within ${CONNECT_TIMEOUT_MS / 1000} s`
        : (result.code || result.message || 'connection ended');
      throw new Error(`Could not connect to the tree on ${this.device} (${reason}). ` +
        'Check that the tree is powered on, and that the PC or phone is not connected to it.');
    }
    if (result.sttyError) this.log.warn(`stty raw failed: ${result.sttyError}`);
    if (this.closed) {
      helper.kill('SIGKILL');
      throw new Error('Link closed (Homebridge is shutting down).');
    }
    this.helper = helper;
    await sleep(CONNECT_SETTLE_MS);
    this.log.info('Connected to the tree.');
  }

  // Sends one frame through the helper and waits for it to be written. A write that does not
  // finish within WRITE_TIMEOUT_MS ends the connection, so the next command reconnects.
  _helperWrite(buf) {
    const helper = this.helper;
    if (!helper) {
      const e = new Error('not connected');
      e.code = 'ENOTCONN';
      return Promise.reject(e);
    }
    const id = ++this.writeId;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        if (helper.pending && helper.pending.id === id) helper.pending = null;
        if (this.helper === helper) this._closeHelper();
        const e = new Error(`write timed out after ${WRITE_TIMEOUT_MS / 1000} s`);
        e.code = 'ETIMEDOUT';
        reject(e);
      }, WRITE_TIMEOUT_MS);
      helper.pending = {
        id,
        resolve: () => { clearTimeout(timer); resolve(); },
        reject: (err) => { clearTimeout(timer); reject(err); },
      };
      try {
        helper.send({ type: 'write', id, data: [...buf] });
      } catch (err) {
        helper.pending = null;
        clearTimeout(timer);
        reject(err);
      }
    });
  }

  // Ends the connection. Killing the helper closes the device, even if it is stuck.
  _closeHelper() {
    const helper = this.helper;
    if (!helper) return;
    this.helper = null;
    helper.kill('SIGKILL');
  }

  _clearIdle() {
    if (this.idleTimer) {
      clearTimeout(this.idleTimer);
      this.idleTimer = null;
    }
  }

  _armIdle() {
    this._clearIdle();
    if (this.holds > 0 || this.helper === null) return;
    this.idleTimer = setTimeout(async () => {
      this.idleTimer = null;
      if (this.holds > 0) return;
      this._closeHelper();
      this.log.info('Released the tree after being idle.');
    }, this.idleMs);
  }
}

class ITwinkleTreePlatform {
  constructor(log, config, api) {
    this.log = log;
    this.config = config || {};
    this.api = api;
    this.Service = api.hap.Service;
    this.Characteristic = api.hap.Characteristic;
    this.cached = [];

    this.name = this.config.name || 'Tree';
    const device = this.config.device || '/dev/rfcomm0';
    const idleMin = clamp(parseInt(this.config.idleReleaseMinutes, 10) || 5, 1, 120);
    this.link = new TreeLink(log, device, idleMin * 60 * 1000);
    this.bulbStepMs = clamp(parseInt(this.config.bulbStepMs, 10) || DEFAULT_BULB_STEP_MS, 15, 200);

    api.on('didFinishLaunching', () => this.setup(device));
    api.on('shutdown', () => {
      this.stopAnimation(false);
      clearTimeout(this.colorTimer);
      clearTimeout(this.brightnessTimer);
      clearTimeout(this.volumeTimer);
      this.link.close();
    });
  }

  configureAccessory(accessory) {
    this.cached.push(accessory);
  }

  setup(device) {
    const uuid = this.api.hap.uuid.generate(`itwinkle-tree:${device}`);
    let acc = this.cached.find((a) => a.UUID === uuid) || null;
    const stale = this.cached.filter((a) => a.UUID !== uuid);
    if (stale.length) this.api.unregisterPlatformAccessories(PLUGIN_NAME, PLATFORM_NAME, stale);
    const isNew = !acc;
    if (isNew) {
      acc = new this.api.platformAccessory(this.name, uuid);
    }
    this.accessory = acc;
    // The name setting changed since last start: rename the accessory and its controls.
    this.renamed = acc.context.configuredName !== undefined && acc.context.configuredName !== this.name;
    if (this.renamed) {
      this.log.info(`Name changed from "${acc.context.configuredName}" to "${this.name}"; renaming controls.`);
      acc.displayName = this.name;
    }
    acc.context.configuredName = this.name;

    // Remembered light state: hue 0 to 360, saturation 0 to 100, brightness 1 to 100.
    acc.context.state = Object.assign({ on: false, hue: 0, sat: 100, brightness: 100, active: null, volume: 15, volumeOn: true },
      acc.context.state || {});
    this.state = acc.context.state;
    // Animations do not survive a restart; do not show one as running.
    if (this.state.active && this.state.active.startsWith('anim-')) this.state.active = null;

    const C = this.Characteristic;
    acc.getService(this.Service.AccessoryInformation)
      .setCharacteristic(C.Manufacturer, 'iTwinkle')
      .setCharacteristic(C.Model, '00684 50L Tree')
      .setCharacteristic(C.SerialNumber, device.replace(/^.*\//, ''));

    this.setupLight();
    this.switches = {};
    // Names start with "Color", "Lights" or "Music" so the Home app's alphabetical list keeps each
    // group together in that order: the color light, then patterns, then songs.
    for (const p of PATTERNS) this.setupSwitch(this.patternId(p), `${this.name} Lights ${p.name}`, (on) => this.onPattern(p, on));
    for (const a of ANIMATIONS) this.setupSwitch(this.animId(a), `${this.name} Lights ${a.name}`, (on) => this.onAnimation(a, on));
    for (const s of SONGS) this.setupSwitch(this.songId(s), `${this.name} Music ${s.name}`, (on) => this.onSong(s, on));
    this.setupVolume();

    // Remove services from older versions of this plugin that are no longer defined.
    const wanted = new Set([LIGHT_ID, VOLUME_ID, ...PATTERNS.map((p) => this.patternId(p)),
      ...ANIMATIONS.map((a) => this.animId(a)), ...SONGS.map((s) => this.songId(s))]);
    if (this.state.active && !wanted.has(this.state.active)) this.state.active = null;
    for (const svc of [...acc.services]) {
      if ((svc.UUID === this.Service.Switch.UUID || svc.UUID === this.Service.Lightbulb.UUID ||
           svc.UUID === this.Service.Fan.UUID) && !wanted.has(svc.subtype)) {
        acc.removeService(svc);
      }
    }

    if (isNew) {
      this.api.registerPlatformAccessories(PLUGIN_NAME, PLATFORM_NAME, [acc]);
    } else {
      this.api.updatePlatformAccessories([acc]);
    }
    this.log.info(`Ready: light, ${PATTERNS.length} patterns, ${ANIMATIONS.length} animations, ${SONGS.length} songs, volume.`);
  }

  // Service ids. The "v2" ids came with the Color, Lights and Music names; new ids make the Home app
  // pick up the new names instead of keeping the ones it saw at pairing.
  patternId(p) {
    return `pattern-v2-${p.key}`;
  }

  songId(s) {
    return `song-v2-${s.key}`;
  }

  animId(a) {
    return `anim-v2-${a.key}`;
  }

  // ConfiguredName is what the Home app shows. It is set when a control is created, and again
  // when the plugin's name setting changes; otherwise names the user edited in the Home app stay.
  serviceFor(type, name, subtype) {
    const acc = this.accessory;
    let svc = acc.getServiceById(type, subtype);
    if (!svc) svc = acc.addService(type, name, subtype);
    svc.setCharacteristic(this.Characteristic.Name, name);
    if (!svc.testCharacteristic(this.Characteristic.ConfiguredName)) {
      svc.addOptionalCharacteristic(this.Characteristic.ConfiguredName);
      svc.setCharacteristic(this.Characteristic.ConfiguredName, name);
    } else if (this.renamed) {
      svc.setCharacteristic(this.Characteristic.ConfiguredName, name);
    }
    return svc;
  }

  setupLight() {
    const C = this.Characteristic;
    const svc = this.serviceFor(this.Service.Lightbulb, `${this.name} Color`, LIGHT_ID);
    this.light = svc;
    svc.getCharacteristic(C.On)
      .onGet(() => this.state.on)
      .onSet((v) => this.onLightOn(v));
    svc.getCharacteristic(C.Brightness)
      .onGet(() => this.state.brightness)
      .onSet((v) => this.onBrightness(v));
    svc.getCharacteristic(C.Hue)
      .onGet(() => this.state.hue)
      .onSet((v) => this.onColorPart('hue', v));
    svc.getCharacteristic(C.Saturation)
      .onGet(() => this.state.sat)
      .onSet((v) => this.onColorPart('sat', v));
  }

  setupSwitch(subtype, name, handler) {
    const C = this.Characteristic;
    const svc = this.serviceFor(this.Service.Switch, name, subtype);
    svc.getCharacteristic(C.On)
      .onGet(() => this.state.active === subtype)
      .onSet((v) => handler(v));
    this.switches[subtype] = svc;
  }

  rgb() {
    return hueSatToRgb15(this.state.hue, this.state.sat);
  }

  // Marks one switch active (or none) and updates the others in the Home app.
  setActive(subtype) {
    this.cancelPendingSave();
    // Anything else taking over the tree ends a running animation.
    if (this.anim && this.anim.id !== subtype) this.stopAnimation(false);
    this.state.active = subtype;
    for (const [key, svc] of Object.entries(this.switches)) {
      svc.updateCharacteristic(this.Characteristic.On, key === subtype);
    }
  }

  setLightOn(on) {
    this.state.on = on;
    this.light.updateCharacteristic(this.Characteristic.On, on);
  }

  run(entries, what) {
    this.cancelPendingSave();
    this.link.send(entries).catch((err) => {
      this.log.error(`${what}: ${err.message}`);
      if (err.unreachable) this.markUnreachable();
    });
  }

  // The tree could not be reached, for example because its smart outlet is off. Show it as off
  // in the Home app so the controls do not claim something the tree is not doing.
  markUnreachable() {
    this.stopAnimation(false);
    this.setActive(null);
    this.setLightOn(false);
  }

  // Volume as a fan: its speed slider (0 to 100 %) sets the speaker volume 0 to 30.
  // HomeKit has no volume control for this kind of accessory, so a fan is the usual stand-in.
  setupVolume() {
    const C = this.Characteristic;
    const svc = this.serviceFor(this.Service.Fan, `${this.name} Volume`, VOLUME_ID);
    this.volumeSvc = svc;
    svc.getCharacteristic(C.On)
      .onGet(() => this.state.volumeOn)
      .onSet((v) => this.onVolumeOn(v));
    svc.getCharacteristic(C.RotationSpeed)
      .onGet(() => Math.round(this.state.volume / 30 * 100))
      .onSet((v) => this.onVolumeLevel(v));
  }

  // Sends the current volume once the slider has settled. The app sends volume twice,
  // one second apart.
  scheduleVolume() {
    clearTimeout(this.volumeTimer);
    this.volumeTimer = setTimeout(() => {
      const f = volumeFrame(this.state.volumeOn ? this.state.volume : 0);
      this.run([{ frame: f, waitMs: 1000 }, { frame: f }], 'Volume');
    }, SLIDER_DEBOUNCE_MS);
  }

  onVolumeOn(on) {
    this.state.volumeOn = on;
    this.scheduleVolume();
  }

  onVolumeLevel(percent) {
    const level = Math.round(clamp(percent, 0, 100) / 100 * 30);
    if (level === 0) {
      this.state.volumeOn = false;
      this.volumeSvc.updateCharacteristic(this.Characteristic.On, false);
    } else {
      this.state.volume = level;
      this.state.volumeOn = true;
    }
    this.scheduleVolume();
  }

  // Runs an animation that sends its own frames. Only one runs at a time.
  startAnimation(id, fn) {
    this.stopAnimation(false);
    this.cancelPendingSave();
    const anim = { id, cancelled: false, finishOnStop: false };
    this.anim = anim;
    fn(anim)
      .catch((err) => {
        this.log.error(`Animation: ${err.message}`);
        if (err.unreachable) this.markUnreachable();
      })
      .finally(() => { if (this.anim === anim) this.anim = null; });
  }

  // finishOnStop: the user switched the animation off, so it leaves the tree in a clean state:
  // Wander saves its last color (FF 28, like lifting a finger in the app) and the Tree Color
  // light shows that color; the rainbows turn the tree off and the light shows off.
  stopAnimation(finishOnStop) {
    if (!this.anim) return;
    this.anim.cancelled = true;
    this.anim.finishOnStop = finishOnStop;
    if (finishOnStop) this.stopping = this.anim;
    this.anim = null;
  }

  // Any new command wins over whatever a stopping animation was about to send.
  cancelPendingSave() {
    if (this.stopping) {
      this.stopping.finishOnStop = false;
      this.stopping = null;
    }
  }

  sendNow(f) {
    return this.link.send([{ frame: f, noGap: true }]);
  }

  onAnimation(a, on) {
    const subtype = this.animId(a);
    if (!on) {
      if (this.state.active === subtype) {
        this.stopAnimation(true);
        this.state.active = null;
      }
      return;
    }
    clearTimeout(this.colorTimer);
    this.setActive(subtype);
    this.setLightOn(true);
    if (a.key === 'wander') this.startAnimation(subtype, (anim) => this.runWander(anim));
    else if (a.key === 'rainbowflow') this.startAnimation(subtype, (anim) => this.runRainbowFlow(anim));
    else if (a.key === 'rainbowwipe') this.startAnimation(subtype, (anim) => this.runRainbowWipe(anim));
  }

  // When a rainbow is switched off, turn the tree off and show the light as off, so the controls
  // match the tree instead of leaving a half-painted or half-faded rainbow.
  async finishRainbow(anim) {
    if (this.stopping === anim) this.stopping = null;
    if (!anim.finishOnStop) return;
    await this.link.send([{ frame: solidFrame([0, 0, 0]) }]);
    if (anim.finishOnStop) this.setLightOn(false);
  }

  // Sets the Tree Color light's hue and saturation in state and in the Home app.
  showLightColor(hue, sat) {
    this.state.hue = hue;
    this.state.sat = sat;
    this.light.updateCharacteristic(this.Characteristic.Hue, hue);
    this.light.updateCharacteristic(this.Characteristic.Saturation, sat);
  }

  // Endless glides around the outer ring of the color wheel. Each new color is at least
  // 60 degrees of hue from the last. Holds the connection while it runs.
  async runWander(anim) {
    this.link.hold();
    let current = null;
    let currentHue = null;
    try {
      await this.link.send([{ frame: dimFrame(this.state.brightness) }]);
      let hue = Math.random() * 360;
      while (!anim.cancelled) {
        let newHue;
        let diff;
        do {
          newHue = Math.random() * 360;
          diff = Math.abs(newHue - hue) % 360;
          if (diff > 180) diff = 360 - diff;
        } while (diff < 60);
        const delta = ((newHue - hue + 540) % 360) - 180;
        for (let i = 1; i <= GLIDE_STEPS && !anim.cancelled; i++) {
          currentHue = (((hue + delta * i / GLIDE_STEPS) % 360) + 360) % 360;
          current = hueSatToRgb15(currentHue, 100);
          await this.sendNow(previewFrame(current));
          await sleep(GLIDE_STEP_MS);
        }
        hue = newHue;
      }
    } finally {
      this.link.release();
      if (this.stopping === anim) this.stopping = null;
      if (anim.finishOnStop && current) {
        await this.link.send([{ frame: solidFrame(current) }]);
        // Show the saved color on the Tree Color light, so its control matches the tree.
        if (anim.finishOnStop) this.showLightColor(Math.round(currentHue), 100);
      }
    }
  }

  // A full rainbow around all 50 bulbs that flows up the tree until switched off. Bulbs are
  // repainted one at a time, bottom to top, bulbStepMs apart; each pass shifts
  // the colors up by RAINBOW_SHIFT_BULBS. Holds the connection while it runs. Switching it off
  // leaves the last rainbow on the tree.
  async runRainbowFlow(anim) {
    this.link.hold();
    try {
      await this.link.send([
        { frame: dimFrame(this.state.brightness) },
        { frame: solidFrame([0, 0, 0]), waitMs: BULB_MODE_SWITCH_MS },
      ]);
      let offset = 0;
      let first = true;
      while (!anim.cancelled) {
        for (let b = 0; b < 50 && !anim.cancelled; b++) {
          const hue = ((b - offset) / 50 * 360 + 360 * 100) % 360;
          await this.sendNow(bulbFrame(b, hueSatToRgb15(hue, 100)));
          await sleep(this.bulbStepMs);
          // The bottom bulb of the first pass can arrive before the tree finishes switching modes.
          if (first && b === 0) {
            await this.sendNow(bulbFrame(0, hueSatToRgb15(hue, 100)));
            await sleep(this.bulbStepMs);
            first = false;
          }
        }
        offset = (offset + RAINBOW_SHIFT_BULBS) % 50;
      }
    } finally {
      this.link.release();
      await this.finishRainbow(anim);
    }
  }

  // Paints the rainbow bulb by bulb from the bottom (red) to the top (magenta), holds it, then fades
  // it out as a wave from the bottom to the top. Then the same in reverse: red at the top, painted
  // and faded from the top down. Repeats until switched off. Holds the connection while it runs.
  async runRainbowWipe(anim) {
    this.link.hold();
    try {
      await this.link.send([
        { frame: dimFrame(this.state.brightness) },
        { frame: solidFrame([0, 0, 0]), waitMs: BULB_MODE_SWITCH_MS },
      ]);
      const up = [...Array(50).keys()];
      const down = [...up].reverse();
      let first = true;
      let reverse = false;
      while (!anim.cancelled) {
        const order = reverse ? down : up;
        // Red starts where the painting starts.
        const colorOf = (b) => hueSatToRgb15((reverse ? 49 - b : b) / 49 * 300, 100);

        for (const b of order) {
          if (anim.cancelled) return;
          await this.sendNow(bulbFrame(b, colorOf(b)));
          await sleep(this.bulbStepMs);
          if (first) {
            // The first bulb can arrive before the tree finishes switching modes.
            await this.sendNow(bulbFrame(b, colorOf(b)));
            await sleep(this.bulbStepMs);
            first = false;
          }
        }

        // Clean-up pass: send every bulb again so a dropped paint frame does not leave a gap.
        for (const b of order) {
          if (anim.cancelled) return;
          await this.sendNow(bulbFrame(b, colorOf(b)));
          await sleep(this.bulbStepMs);
        }

        for (let waited = 0; waited < WIPE_HOLD_MS && !anim.cancelled; waited += 100) await sleep(100);

        const steps = WIPE_FADE_LEVELS.length;
        for (let tick = 0; tick < order.length + steps - 1; tick++) {
          for (let i = Math.max(0, tick - steps + 1); i <= Math.min(tick, order.length - 1); i++) {
            if (anim.cancelled) return;
            const b = order[i];
            const f = WIPE_FADE_LEVELS[tick - i];
            const rgb = colorOf(b).map((c) => Math.round(c * f));
            await this.sendNow(bulbFrame(b, rgb));
            await sleep(this.bulbStepMs);
          }
        }
        // Clean-up pass: every bulb off again, so a dropped frame does not leave a bulb lit.
        for (const b of order) {
          if (anim.cancelled) return;
          await this.sendNow(bulbFrame(b, [0, 0, 0]));
          await sleep(this.bulbStepMs);
        }
        reverse = !reverse;
      }
    } finally {
      this.link.release();
      await this.finishRainbow(anim);
    }
  }

  onLightOn(on) {
    if (on === this.state.on && this.state.active === null) return;
    this.state.on = on;
    this.setActive(null);
    if (on) {
      this.run([
        { frame: solidFrame(this.rgb()) },
        { frame: dimFrame(this.state.brightness) },
      ], 'Turn on');
    } else {
      this.run([{ frame: solidFrame([0, 0, 0]) }], 'Turn off');
    }
  }

  onBrightness(value) {
    this.state.brightness = clamp(value, 1, 100);
    // From off, the dimmer alone does not relight the tree: send the color too.
    if (!this.state.on) {
      this.setLightOn(true);
      this.setActive(null);
      this.relight = true;
    }
    clearTimeout(this.brightnessTimer);
    this.brightnessTimer = setTimeout(() => {
      const entries = [];
      if (this.relight) entries.push({ frame: solidFrame(this.rgb()) });
      this.relight = false;
      entries.push({ frame: dimFrame(this.state.brightness) });
      this.run(entries, 'Brightness');
    }, SLIDER_DEBOUNCE_MS);
  }

  onColorPart(part, value) {
    this.state[part] = value;
    clearTimeout(this.colorTimer);
    this.colorTimer = setTimeout(() => {
      // A color choice ends any pattern or song, the same as choosing a color in the app.
      this.setActive(null);
      if (!this.state.on) this.setLightOn(true);
      this.run([{ frame: solidFrame(this.rgb()) }], 'Color');
    }, COLOR_DEBOUNCE_MS);
  }

  onPattern(p, on) {
    const subtype = this.patternId(p);
    if (!on) {
      if (this.state.active === subtype) {
        this.setActive(null);
        this.setLightOn(false);
        this.run([{ frame: solidFrame([0, 0, 0]) }], 'Pattern off');
      }
      return;
    }
    clearTimeout(this.colorTimer);
    this.setActive(subtype);
    this.setLightOn(true);
    const rgb = this.rgb();
    let entries;
    if (p.key === 'steady') {
      // Steady in a color is one solid color frame.
      entries = [{ frame: solidFrame(rgb) }];
    } else if (p.colorInFrame) {
      entries = [{ frame: frame(p.code, [0xFE, rgb[2], rgb[1], rgb[0]]) }];
    } else if (p.colorable) {
      // Pattern, then the light's color at 0.5 s and again at 1 s so it lands once the tree has switched.
      const color = patternColorFrame(rgb, p.key === 'fade' ? 0x00 : 0xFE);
      entries = [
        { frame: frame(p.code, p.params), waitMs: 500 },
        { frame: color, waitMs: 500, noGap: true },
        { frame: color, noGap: true },
      ];
    } else {
      entries = [{ frame: frame(p.code, p.params) }];
    }
    this.run(entries, p.name);
  }

  onSong(s, on) {
    const subtype = this.songId(s);
    if (!on) {
      if (this.state.active === subtype) {
        this.setActive(null);
        this.run([{ frame: frame(PAUSE_CODE, []) }], 'Pause');
      }
      return;
    }
    clearTimeout(this.colorTimer);
    this.setActive(subtype);
    this.setLightOn(true);
    this.run([{ frame: frame(s.code, []) }], s.name);
  }
}

module.exports = (api) => {
  api.registerPlatform(PLUGIN_NAME, PLATFORM_NAME, ITwinkleTreePlatform);
};

module.exports.ITwinkleTreePlatform = ITwinkleTreePlatform;
module.exports.TreeLink = TreeLink;
module.exports.hueSatToRgb15 = hueSatToRgb15;
