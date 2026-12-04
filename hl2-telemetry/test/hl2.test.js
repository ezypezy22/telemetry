'use strict';
const test = require('node:test');
const assert = require('node:assert');
const hl2 = require('../src/hl2');

function ep6(seq, frames) {
  const b = Buffer.alloc(hl2.EP6_LEN);
  b[0] = 0xef; b[1] = 0xfe; b[2] = 0x01; b[3] = 0x06;
  b.writeUInt32BE(seq, 4);
  [8, 520].forEach((off, i) => {
    b[off] = b[off + 1] = b[off + 2] = 0x7f;
    frames[i].forEach((v, j) => { b[off + 3 + j] = v; });
  });
  return b;
}

test('discovery and start packets', () => {
  assert.deepStrictEqual([...hl2.discoveryPacket().subarray(0, 3)], [0xef, 0xfe, 0x02]);
  assert.strictEqual(hl2.discoveryPacket().length, 63);
  assert.deepStrictEqual([...hl2.startPacket(true).subarray(0, 4)], [0xef, 0xfe, 0x04, 0x01]);
  assert.strictEqual(hl2.startPacket(false)[3], 0x00);
});

test('broadcast addresses include the limited broadcast and look valid', () => {
  const b = hl2.broadcastAddresses();
  assert.ok(b.includes('255.255.255.255'));
  assert.ok(b.every((a) => /^\d+\.\d+\.\d+\.\d+$/.test(a)));
});

test('idle packet never sets MOX', () => {
  const p = hl2.idlePacket(5);
  assert.strictEqual(p[11] & 1, 0);
  assert.strictEqual(p[523] & 1, 0);
  assert.strictEqual(p.readUInt32BE(4), 5);
});

test('parseDiscovery', () => {
  const r = Buffer.alloc(60);
  r[0] = 0xef; r[1] = 0xfe; r[2] = 2;
  Buffer.from([1, 2, 3, 4, 5, 6]).copy(r, 3);
  r[9] = 73; r[10] = 6;
  const d = hl2.parseDiscovery(r);
  assert.strictEqual(d.mac, '01:02:03:04:05:06');
  assert.strictEqual(d.boardName, 'Hermes Lite');
  assert.strictEqual(d.busy, false);
  assert.strictEqual(hl2.parseDiscovery(Buffer.from([1, 2, 3])), null);
});

test('decoder reads the round-robin telemetry words', () => {
  const d = new hl2.Decoder();
  d.ingest(ep6(1, [[0x00, 0x01, 0, 0, 73], [0x08, 0x03, 0xe8, 0x01, 0x00]]));
  d.ingest(ep6(2, [[0x10, 0x00, 0x02, 0x02, 0x00], [0x18, 0, 0, 0x03, 0x30]]));
  const s = d.snapshot();
  assert.strictEqual(s.adcOverload, true);
  assert.strictEqual(s.gatewareVersion, 73);
  assert.strictEqual(s.ain.ain5, 0x03e8);
  assert.strictEqual(s.ain.ain1, 0x0100);
  assert.strictEqual(s.ain.ain2, 0x0002);
  assert.strictEqual(s.ain.ain3, 0x0200);
  assert.strictEqual(s.ain.ain6, 0x0330);
  assert.strictEqual(s.packets, 2);
  assert.strictEqual(s.lost, 0);
});

test('decoder counts lost packets and PTT bits', () => {
  const d = new hl2.Decoder();
  d.ingest(ep6(10, [[0x01, 0, 0, 0, 0], [0x01, 0, 0, 0, 0]]));
  d.ingest(ep6(13, [[0x06, 0, 0, 0, 0], [0x06, 0, 0, 0, 0]]));
  const s = d.snapshot();
  assert.strictEqual(s.lost, 2);
  assert.strictEqual(s.ptt, false);
  assert.strictEqual(s.dash, true);
  assert.strictEqual(s.dot, true);
});

test('unknown addresses are kept for diagnostics', () => {
  const d = new hl2.Decoder();
  d.ingest(ep6(1, [[0x20, 1, 2, 3, 4], [0x28, 5, 6, 7, 8]]));
  const a = d.snapshot().addresses;
  assert.deepStrictEqual(a[4].bytes, [1, 2, 3, 4]);
  assert.deepStrictEqual(a[5].bytes, [5, 6, 7, 8]);
});

test('conversions give sensible values for a typical HL2', () => {
  const raw = (v) => Math.round((v / 3.26) * 4096);
  assert.ok(Math.abs(hl2.convert.temperatureC(raw(0.5 + 0.30)) - 30) < 0.2);
  assert.ok(Math.abs(hl2.convert.supplyVolts(raw(13.8 * 1.1 / 23.1)) - 13.8) < 0.1);
  assert.ok(Math.abs(hl2.convert.paCurrentA(raw(0.6)) - 0.3) < 0.01);
});

test('client discovers and streams from the simulator over UDP', async () => {
  const { spawn } = require('node:child_process');
  const path = require('node:path');
  const sim = spawn(process.execPath, [path.join(__dirname, '..', 'tools', 'sim.js')]);
  const client = new hl2.Hl2Client();
  try {
    await new Promise((resolve, reject) => {
      sim.stdout.on('data', (d) => d.toString().includes('listening') && resolve());
      sim.on('error', reject);
      setTimeout(() => reject(new Error('simulator did not start')), 5000);
    });
    const radios = await client.discover({ host: '127.0.0.1', timeoutMs: 600 });
    assert.ok(radios.length >= 1, 'radio found');
    assert.strictEqual(radios[0].boardName, 'Hermes Lite');

    client.start('127.0.0.1');
    await new Promise((resolve, reject) => {
      const t = setTimeout(() => reject(new Error('no telemetry')), 5000);
      client.on('packet', () => {
        const s = client.decoder.snapshot();
        if (s.temperatureC != null && s.supplyV != null && s.paCurrentA != null && s.packets > 20) { clearTimeout(t); resolve(); }
      });
    });
    const s = client.decoder.snapshot();
    assert.ok(s.temperatureC > 20 && s.temperatureC < 45, `temp ${s.temperatureC}`);
    assert.ok(s.supplyV > 13 && s.supplyV < 14.2, `volts ${s.supplyV}`);
    assert.ok(s.paCurrentA > 0.2 && s.paCurrentA < 1.2, `amps ${s.paCurrentA}`);
    assert.strictEqual(s.gatewareVersion, 73);
  } finally {
    client.stop();
    sim.kill();
  }
});
