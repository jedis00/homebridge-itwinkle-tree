'use strict';

// Holds the tree's serial device for the plugin. Opening an RFCOMM device blocks until the tree
// answers, and never returns if the tree is powered off. Doing the open here means the plugin can
// always end a stuck attempt by killing this process, and nothing stays stuck inside Homebridge.
//
// Started by index.js with child_process.fork. Messages:
//   to the plugin:   { type: 'open' } | { type: 'error', code, message } | { type: 'ack', id, code, message }
//   from the plugin: { type: 'write', id, data: [byte, ...] }

const fs = require('fs');
const { execFile } = require('child_process');

const device = process.argv[2];
let fd = null;

// Exit at once if the plugin goes away. SIGKILL rather than process.exit, because exit waits for
// a stuck open to return first.
const die = () => process.kill(process.pid, 'SIGKILL');
process.on('disconnect', die);

function send(msg) {
  if (process.connected) process.send(msg);
}

fs.open(device, fs.constants.O_WRONLY | fs.constants.O_NOCTTY, (err, f) => {
  if (err) {
    send({ type: 'error', code: err.code, message: err.message });
    return;
  }
  fd = f;
  // Raw mode, so bytes such as 0A are not translated by the terminal layer.
  execFile('stty', ['-F', device, 'raw', '-echo'], (sttyErr) => {
    send({ type: 'open', sttyError: sttyErr ? sttyErr.message : null });
  });
});

process.on('message', (msg) => {
  if (!msg || msg.type !== 'write') return;
  if (fd === null) {
    send({ type: 'ack', id: msg.id, code: 'ENOTCONN', message: 'not connected' });
    return;
  }
  const buf = Buffer.from(msg.data);
  fs.write(fd, buf, 0, buf.length, null, (err) => {
    send({ type: 'ack', id: msg.id, code: err ? err.code : null, message: err ? err.message : null });
  });
});
