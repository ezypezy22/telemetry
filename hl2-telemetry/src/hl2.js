'use strict';
// Hermes Lite 2 telemetry over the OpenHPSDR "Protocol 1" UDP stream.
//
// The radio sends 1032-byte UDP packets ("EP6"): an 8-byte header, then two 512-byte frames. Each
// frame starts 7F 7F 7F, followed by five control bytes C0..C4 and IQ samples. C0 bits 7..3 are a
// round-robin address that says which telemetry words C1..C4 carry. We only read those words.
//
// NOTHING HERE TRANSMITS. The only packets we send are discovery, start/stop, and optional idle
// command frames whose control bytes are all zero (MOX = 0).

const dgram = require('node:dgram');
const { EventEmitter } = require('node:events');
const os = require('node:os');

const PORT = 1024;
const EP6_LEN = 1032;
const BOARDS = { 0: 'Metis', 1: 'Hermes', 2: 'Griffin', 4: 'Angelia', 5: 'Orion', 6: 'Hermes Lite', 10: 'Orion MkII' };

const discoveryPacket = () => {
  const b = Buffer.alloc(63);
  b[0] = 0xef; b[1] = 0xfe; b[2] = 0x02;
  return b;
};

const startPacket = (on) => {
  const b = Buffer.alloc(64);
  b[0] = 0xef; b[1] = 0xfe; b[2] = 0x04; b[3] = on ? 0x01 : 0x00;
  return b;
};

/** A command packet with every control byte zero: 48 kHz, one receiver, MOX off, no TX audio. */
const idlePacket = (seq) => {
  const b = Buffer.alloc(EP6_LEN);
  b[0] = 0xef; b[1] = 0xfe; b[2] = 0x01; b[3] = 0x02;
  b.writeUInt32BE(seq >>> 0, 4);
  for (const off of [8, 520]) { b[off] = 0x7f; b[off + 1] = 0x7f; b[off + 2] = 0x7f; }
  return b;
};

/** Broadcast address of every active IPv4 interface, so discovery also works with several NICs or a VPN. */
function broadcastAddresses() {
  const out = new Set(['255.255.255.255']);
  for (const list of Object.values(os.networkInterfaces())) {
    for (const i of list || []) {
      if (i.family !== 'IPv4' || i.internal) continue;
      const ip = i.address.split('.').map(Number);
      const mask = i.netmask.split('.').map(Number);
      out.add(ip.map((o, k) => (o & mask[k]) | (~mask[k] & 255)).join('.'));
    }
  }
  return [...out];
}

function parseDiscovery(buf) {
  if (buf.length < 11 || buf[0] !== 0xef || buf[1] !== 0xfe || (buf[2] !== 2 && buf[2] !== 3)) return null;
  return {
    busy: buf[2] === 3,
    mac: [...buf.subarray(3, 9)].map((x) => x.toString(16).padStart(2, '0')).join(':'),
    gateware: buf[9],
    board: buf[10],
    boardName: BOARDS[buf[10]] || `board ${buf[10]}`,
    raw: buf.subarray(0, Math.min(buf.length, 60)).toString('hex'),
  };
}

function parseEP6(buf) {
  if (buf.length < EP6_LEN || buf[0] !== 0xef || buf[1] !== 0xfe || buf[2] !== 0x01 || buf[3] !== 0x06) return null;
  const frames = [];
  for (const off of [8, 520]) {
    if (buf[off] !== 0x7f || buf[off + 1] !== 0x7f || buf[off + 2] !== 0x7f) continue;
    frames.push([buf[off + 3], buf[off + 4], buf[off + 5], buf[off + 6], buf[off + 7]]);
  }
  return { seq: buf.readUInt32BE(4), frames };
}

// ---------------------------------------------------------------------------------------------
// Conversions. UNVERIFIED: these follow the Hermes-Lite 2 conventions as remembered (12-bit ADC
// words, 3.26 V reference, MCP9700-style temperature sensor, 0.04 ohm x 50 current sense, 23.1:1.1
// supply divider). Check them against a reference program and fix here; the raw words are always
// shown in the UI so a mismatch is easy to spot.
const VREF = 3.26;
const adcVolts = (raw) => (VREF * raw) / 4096;
const convert = {
  temperatureC: (raw) => (adcVolts(raw) - 0.5) / 0.01,
  supplyVolts: (raw) => adcVolts(raw) * (22 + 1.1) / 1.1,
  paCurrentA: (raw) => adcVolts(raw) / 50 / 0.04,
};

/** Which telemetry word feeds which metric (HL2 mapping as remembered; verify with a probe log). */
const MAPPING = {
  temperature: 'ain5',
  forward: 'ain1',
  reverse: 'ain2',
  current: 'ain3',
  supply: 'ain6',
};

class Decoder {
  constructor() { this.reset(); }

  reset() {
    this.packets = 0;
    this.lost = 0;
    this.lastSeq = null;
    this.ptt = false;
    this.dash = false;
    this.dot = false;
    this.adcOverload = false;
    this.gatewareVersion = null;
    this.ain = { ain1: null, ain2: null, ain3: null, ain4: null, ain5: null, ain6: null };
    /** address -> { bytes: [c1..c4], count } for every address seen, decoded or not. */
    this.addresses = {};
  }

  ingest(buf) {
    const p = parseEP6(buf);
    if (!p) return false;
    if (this.lastSeq !== null) {
      const gap = ((p.seq - this.lastSeq - 1) >>> 0);
      if (gap > 0 && gap < 1000) this.lost += gap;
    }
    this.lastSeq = p.seq;
    this.packets++;
    for (const [c0, c1, c2, c3, c4] of p.frames) {
      this.ptt = !!(c0 & 1);
      this.dash = !!(c0 & 2);
      this.dot = !!(c0 & 4);
      const addr = c0 >> 3;
      const a = (this.addresses[addr] ||= { bytes: [0, 0, 0, 0], count: 0 });
      a.bytes = [c1, c2, c3, c4];
      a.count++;
      const w1 = (c1 << 8) | c2;
      const w2 = (c3 << 8) | c4;
      switch (addr) {
        case 0: this.adcOverload = !!(c1 & 1); this.gatewareVersion = c4; break;
        case 1: this.ain.ain5 = w1; this.ain.ain1 = w2; break;
        case 2: this.ain.ain2 = w1; this.ain.ain3 = w2; break;
        case 3: this.ain.ain4 = w1; this.ain.ain6 = w2; break;
        default: break;
      }
    }
    return true;
  }

  /** Current decoded values; null until the radio has sent the relevant word. */
  snapshot() {
    const raw = (name) => this.ain[MAPPING[name]];
    const conv = (name, fn) => (raw(name) == null ? null : fn(raw(name)));
    return {
      ptt: this.ptt,
      dash: this.dash,
      dot: this.dot,
      adcOverload: this.adcOverload,
      gatewareVersion: this.gatewareVersion,
      packets: this.packets,
      lost: this.lost,
      ain: { ...this.ain },
      temperatureC: conv('temperature', convert.temperatureC),
      supplyV: conv('supply', convert.supplyVolts),
      paCurrentA: conv('current', convert.paCurrentA),
      forwardRaw: raw('forward'),
      reverseRaw: raw('reverse'),
      addresses: Object.fromEntries(Object.entries(this.addresses).map(([k, v]) => [k, { bytes: [...v.bytes], count: v.count }])),
    };
  }
}

/** Discovery, streaming and watchdog. Emits 'packet' (Decoder updated), 'state' and 'error'. */
class Hl2Client extends EventEmitter {
  constructor() {
    super();
    this.decoder = new Decoder();
    this.sock = null;
    this.host = null;
    this.state = 'idle'; // idle | starting | streaming | stalled
    this.idleSeq = 0;
    this.lastPacketAt = 0;
    this.timers = [];
  }

  /** Broadcast discovery (and unicast to `host` if given). Resolves with the radios that answered. */
  discover({ host, timeoutMs = 1500 } = {}) {
    return new Promise((resolve) => {
      const sock = dgram.createSocket({ type: 'udp4', reuseAddr: true });
      const found = new Map();
      sock.on('message', (msg, rinfo) => {
        const d = parseDiscovery(msg);
        if (d) found.set(rinfo.address, { ...d, address: rinfo.address });
      });
      sock.on('error', () => { try { sock.close(); } catch {} resolve([...found.values()]); });
      sock.bind(0, () => {
        try { sock.setBroadcast(true); } catch {}
        const send = (addr) => sock.send(discoveryPacket(), PORT, addr, () => {});
        broadcastAddresses().forEach(send);
        if (host) send(host);
        setTimeout(() => { try { sock.close(); } catch {} resolve([...found.values()]); }, timeoutMs);
      });
    });
  }

  start(host, { idleFrames = true } = {}) {
    this.stop();
    this.host = host;
    this.decoder.reset();
    this.setState('starting');
    const sock = dgram.createSocket({ type: 'udp4', reuseAddr: true });
    this.sock = sock;
    sock.on('message', (msg) => {
      if (this.decoder.ingest(msg)) {
        this.lastPacketAt = Date.now();
        if (this.state !== 'streaming') this.setState('streaming');
        this.emit('packet');
      }
    });
    sock.on('error', (e) => this.emit('error', e));
    sock.bind(0, () => {
      const kick = () => sock.send(startPacket(true), PORT, host, () => {});
      kick();
      // Re-send start until data flows, and whenever the stream goes quiet.
      this.timers.push(setInterval(() => {
        if (Date.now() - this.lastPacketAt > 2000) {
          if (this.state === 'streaming') this.setState('stalled');
          kick();
        }
      }, 2000));
      if (idleFrames) {
        this.timers.push(setInterval(() => {
          sock.send(idlePacket(this.idleSeq++), PORT, host, () => {});
        }, 250));
      }
    });
  }

  stop() {
    for (const t of this.timers) clearInterval(t);
    this.timers = [];
    if (this.sock) {
      const sock = this.sock;
      this.sock = null;
      try { sock.send(startPacket(false), PORT, this.host, () => { try { sock.close(); } catch {} }); }
      catch { try { sock.close(); } catch {} }
    }
    this.setState('idle');
  }

  setState(s) {
    if (this.state !== s) { this.state = s; this.emit('state', s); }
  }
}

module.exports = {
  PORT, EP6_LEN, BOARDS, MAPPING, convert,
  broadcastAddresses, discoveryPacket, startPacket, idlePacket, parseDiscovery, parseEP6, Decoder, Hl2Client,
};
