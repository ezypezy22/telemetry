'use strict';
// Pretends to be a Hermes Lite 2 on localhost so the app can be tried without hardware.
//   node tools/sim.js            then connect HL2 Telemetry to 127.0.0.1
// It answers discovery, and after a start command streams EP6 packets with slowly varying telemetry.
const dgram = require('node:dgram');
const { PORT, EP6_LEN } = require('../src/hl2');

const sock = dgram.createSocket({ type: 'udp4', reuseAddr: true });
let client = null;
let seq = 0;
let n = 0;

const adc = (volts) => Math.round((volts / 3.26) * 4096);
const word = (b, off, v) => { b[off] = (v >> 8) & 0xff; b[off + 1] = v & 0xff; };

function frame(b, off, addr, tx, fill) {
  b[off] = b[off + 1] = b[off + 2] = 0x7f;
  b[off + 3] = (addr << 3) | (tx ? 1 : 0);
  fill(off + 4);
}

function telemetryPacket() {
  const t = n / 40;                          // ~10 s per unit at 4 packets per... close enough
  const tx = Math.sin(t / 6) > 0.7;          // key down periodically
  const tempC = 30 + 6 * Math.sin(t / 30) + (tx ? 4 : 0);
  const volts = 13.7 - (tx ? 0.25 : 0) + 0.03 * Math.sin(t);
  const amps = tx ? 0.9 + 0.1 * Math.sin(t * 3) : 0.28;
  const fwd = tx ? 2400 + Math.round(60 * Math.sin(t * 5)) : 4;
  const rev = tx ? 90 : 2;
  const b = Buffer.alloc(EP6_LEN);
  b[0] = 0xef; b[1] = 0xfe; b[2] = 0x01; b[3] = 0x06;
  b.writeUInt32BE(seq++, 4);
  for (const off of [8, 520]) {
    const addr = (n++) % 4;
    frame(b, off, addr, tx, (p) => {
      if (addr === 0) { b[p + 3] = 73; }                                            // gateware version
      if (addr === 1) { word(b, p, adc(0.5 + tempC * 0.01)); word(b, p + 2, fwd); } // AIN5 temp, AIN1 fwd
      if (addr === 2) { word(b, p, rev); word(b, p + 2, adc(amps * 50 * 0.04)); }   // AIN2 rev, AIN3 current
      if (addr === 3) { word(b, p, 0); word(b, p + 2, adc((volts * 1.1) / 23.1)); } // AIN4, AIN6 supply
    });
  }
  return b;
}

sock.on('message', (msg, rinfo) => {
  if (msg[0] !== 0xef || msg[1] !== 0xfe) return;
  if (msg[2] === 0x02) {
    const r = Buffer.alloc(60);
    r[0] = 0xef; r[1] = 0xfe; r[2] = client ? 3 : 2;
    Buffer.from([0x00, 0x1c, 0xc0, 0xa8, 0x00, 0x01]).copy(r, 3);
    r[9] = 73; r[10] = 6;
    sock.send(r, rinfo.port, rinfo.address);
  } else if (msg[2] === 0x04) {
    client = msg[3] ? rinfo : null;
    console.log(client ? `streaming to ${rinfo.address}:${rinfo.port}` : 'stopped');
  } else if (msg[2] === 0x01 && msg[3] === 0x02) {
    // Idle command frame from the app. Check it never asks for transmit.
    if ((msg[11] & 1) || (msg[523] & 1)) console.log('WARNING: client set MOX');
  }
});

setInterval(() => { if (client) sock.send(telemetryPacket(), client.port, client.address); }, 8);
sock.bind(PORT, () => console.log(`HL2 simulator listening on udp/${PORT}`));
