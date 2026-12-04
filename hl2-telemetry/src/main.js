'use strict';
const { app, BrowserWindow, ipcMain, dialog, Notification } = require('electron');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const hl2 = require('./hl2');

const DEFAULTS = {
  host: '',
  fahrenheit: false,
  idleFrames: true,
  alerts: { enabled: true, tempMax: 60, voltMin: 11.0 },
};
const SAMPLE_MS = 4500;
const RETENTION_MS = 24 * 3600 * 1000;
const UNITS = { temperature: 'degC', supply: 'V', current: 'A', dcpower: 'W', forward: 'raw', reverse: 'raw' };

let win = null;
let settings = { ...DEFAULTS };
const client = new hl2.Hl2Client();
let radioInfo = null;
let history = {};            // metric -> [[t, v], ...]
let lastSample = {};
let tx = freshTx();
let txStartedAt = null;
let wasPtt = false;
let capture = freshCapture();
let alertSince = {};
let activeAlerts = [];
let rate = { packets: 0, at: Date.now(), pps: 0 };

const userFile = (name) => path.join(app.getPath('userData'), name);

function freshTx() { return { count: 0, onAirMs: 0, peakTempC: null, peakCurrentA: 0, peakForwardRaw: 0, since: Date.now() }; }
function freshCapture() { return { startedAt: Date.now(), stats: {} }; }

function loadJson(file, fallback) {
  try { return JSON.parse(fs.readFileSync(userFile(file), 'utf8')); } catch { return fallback; }
}
function saveJson(file, value) {
  try { fs.mkdirSync(app.getPath('userData'), { recursive: true }); fs.writeFileSync(userFile(file), JSON.stringify(value)); } catch {}
}

// ---------------------------------------------------------------------------------------------
// Per-tick processing (5 Hz): history, TX stats, capture stats, alerts.

function metricsOf(s) {
  const out = {};
  if (s.temperatureC != null) out.temperature = s.temperatureC;
  if (s.supplyV != null) out.supply = s.supplyV;
  if (s.paCurrentA != null) out.current = s.paCurrentA;
  if (s.supplyV != null && s.paCurrentA != null) out.dcpower = s.supplyV * s.paCurrentA;
  if (s.forwardRaw != null) out.forward = s.forwardRaw;
  if (s.reverseRaw != null) out.reverse = s.reverseRaw;
  return out;
}

function record(metrics, now) {
  for (const [name, v] of Object.entries(metrics)) {
    if (now - (lastSample[name] || 0) < SAMPLE_MS) continue;
    lastSample[name] = now;
    const h = (history[name] ||= []);
    h.push([now, v]);
    const cutoff = now - RETENTION_MS;
    let stale = 0;
    while (stale < h.length && h[stale][0] < cutoff) stale++;
    if (stale) h.splice(0, stale);
  }
}

function trackTx(s, now) {
  if (s.ptt && !wasPtt) { tx.count++; txStartedAt = now; }
  if (!s.ptt && wasPtt && txStartedAt != null) { tx.onAirMs += now - txStartedAt; txStartedAt = null; }
  wasPtt = s.ptt;
  if (s.temperatureC != null) tx.peakTempC = Math.max(tx.peakTempC ?? s.temperatureC, s.temperatureC);
  if (s.ptt) {
    if (s.paCurrentA != null) tx.peakCurrentA = Math.max(tx.peakCurrentA, s.paCurrentA);
    if (s.forwardRaw != null) tx.peakForwardRaw = Math.max(tx.peakForwardRaw, s.forwardRaw);
  }
}

function trackCapture(s) {
  for (const [k, v] of Object.entries(s.ain)) {
    if (v == null) continue;
    const c = (capture.stats[k] ||= { min: v, max: v, sum: 0, n: 0, last: v });
    c.min = Math.min(c.min, v); c.max = Math.max(c.max, v); c.sum += v; c.n++; c.last = v;
  }
}

function evaluateAlerts(s, now) {
  const a = settings.alerts;
  const active = [];
  if (a.enabled) {
    if (s.temperatureC != null && s.temperatureC > a.tempMax) active.push({ id: 'temperature', message: `Temperature ${s.temperatureC.toFixed(1)} °C exceeds ${a.tempMax} °C` });
    if (s.supplyV != null && s.supplyV < a.voltMin) active.push({ id: 'supply', message: `Supply ${s.supplyV.toFixed(2)} V is below ${a.voltMin} V` });
  }
  const ids = new Set(active.map((x) => x.id));
  for (const id of ids) alertSince[id] ??= now;
  for (const id of Object.keys(alertSince)) if (!ids.has(id)) delete alertSince[id];
  const confirmed = active.filter((x) => now - alertSince[x.id] >= 3000);
  for (const x of confirmed) {
    if (!activeAlerts.some((y) => y.id === x.id) && Notification.isSupported()) {
      new Notification({ title: 'HL2 Telemetry alert', body: x.message }).show();
    }
  }
  activeAlerts = confirmed;
}

function tick() {
  const now = Date.now();
  if (now - rate.at >= 1000) {
    rate.pps = Math.round(((client.decoder.packets - rate.packets) * 1000) / (now - rate.at));
    rate.packets = client.decoder.packets;
    rate.at = now;
  }
  const s = client.decoder.snapshot();
  if (client.state === 'streaming') {
    record(metricsOf(s), now);
    trackTx(s, now);
    trackCapture(s);
    evaluateAlerts(s, now);
  }
  if (win && !win.isDestroyed()) {
    win.webContents.send('telemetry', {
      state: client.state,
      host: client.host,
      radio: radioInfo,
      snapshot: s,
      mapping: hl2.MAPPING,
      pps: rate.pps,
      tx: { ...tx, liveMs: txStartedAt ? now - txStartedAt : 0, active: txStartedAt != null },
      alerts: activeAlerts,
    });
  }
}

// ---------------------------------------------------------------------------------------------
// History, export, report

function downsample(points, maxPoints) {
  if (points.length <= maxPoints) return points;
  const step = Math.ceil(points.length / maxPoints);
  const out = [];
  for (let i = 0; i < points.length; i += step) {
    const chunk = points.slice(i, i + step);
    out.push([chunk[0][0], chunk.reduce((a, p) => a + p[1], 0) / chunk.length]);
  }
  return out;
}

function historyWindow(seconds) {
  const cutoff = seconds ? Date.now() - seconds * 1000 : 0;
  const out = {};
  for (const [name, pts] of Object.entries(history)) out[name] = pts.filter((p) => p[0] >= cutoff);
  return out;
}

function maskMac(hex) {
  // Discovery bytes 3..8 are the MAC address: keep the vendor prefix, blank the rest.
  return hex.slice(0, 6 + 6) + '0'.repeat(12) + hex.slice(18);
}

function buildReport(notes) {
  const s = client.decoder.snapshot();
  const seconds = (Date.now() - capture.startedAt) / 1000;
  const ains = Object.fromEntries(Object.entries(capture.stats).map(([k, c]) => [k, { min: c.min, max: c.max, mean: +(c.sum / c.n).toFixed(1), last: c.last, samples: c.n }]));
  return {
    tool: `HL2 Telemetry ${app.getVersion()}`,
    when: new Date().toISOString(),
    system: `${os.platform()} ${os.release()} ${os.arch()}, Electron ${process.versions.electron}`,
    radio: radioInfo && {
      board: radioInfo.boardName, boardId: radioInfo.board, gatewareVersion: radioInfo.gateware, busy: radioInfo.busy,
      macMasked: radioInfo.mac.slice(0, 8) + ':xx:xx:xx', rawDiscoveryMasked: maskMac(radioInfo.raw),
    },
    stream: { state: client.state, seconds: +seconds.toFixed(1), packets: s.packets, lostPackets: s.lost, packetsPerSecond: rate.pps, gatewareFromStream: s.gatewareVersion },
    rawWordStats: ains,
    addressesSeen: s.addresses,
    mappingUsed: hl2.MAPPING,
    decoded: { temperatureC: s.temperatureC, supplyV: s.supplyV, paCurrentA: s.paCurrentA, forwardRaw: s.forwardRaw, reverseRaw: s.reverseRaw },
    flags: { ptt: s.ptt, dash: s.dash, dot: s.dot, adcOverload: s.adcOverload },
    txSession: tx,
    testerNotes: notes || '',
  };
}

function csvFor(windowHistory) {
  const rows = [];
  for (const [name, pts] of Object.entries(windowHistory)) for (const [t, v] of pts) rows.push([t, name, v]);
  rows.sort((a, b) => a[0] - b[0] || (a[1] < b[1] ? -1 : 1));
  return 'timestamp,metric,value,unit\n' + rows.map(([t, n, v]) => `${new Date(t).toISOString()},${n},${Number(v).toFixed(4)},${UNITS[n] || ''}`).join('\n') + '\n';
}

async function saveWithDialog(defaultName, data, filters) {
  const r = await dialog.showSaveDialog(win, { defaultPath: defaultName, filters });
  if (r.canceled || !r.filePath) return null;
  fs.writeFileSync(r.filePath, data);
  return r.filePath;
}

// ---------------------------------------------------------------------------------------------

function registerIpc() {
  ipcMain.handle('settings:get', () => settings);
  ipcMain.handle('settings:set', (_e, patch) => {
    settings = { ...settings, ...patch, alerts: { ...settings.alerts, ...(patch.alerts || {}) } };
    saveJson('settings.json', settings);
    return settings;
  });

  ipcMain.handle('hl2:discover', async (_e, host) => client.discover({ host: host || undefined }));
  ipcMain.handle('hl2:connect', async (_e, host) => {
    const found = await client.discover({ host, timeoutMs: 1200 });
    radioInfo = found.find((r) => r.address === host) || found[0] || null;
    capture = freshCapture();
    lastSample = {};
    client.start(host, { idleFrames: settings.idleFrames });
    settings.host = host;
    saveJson('settings.json', settings);
    return radioInfo;
  });
  ipcMain.handle('hl2:disconnect', () => { client.stop(); });

  ipcMain.handle('history:get', (_e, seconds) => {
    const h = historyWindow(seconds);
    return Object.fromEntries(Object.entries(h).map(([k, v]) => [k, downsample(v, 240)]));
  });
  ipcMain.handle('tx:reset', () => { tx = freshTx(); });

  ipcMain.handle('export:history', async (_e, { format, seconds }) => {
    const h = historyWindow(seconds);
    const stamp = new Date().toISOString().replace(/[:T]/g, '-').slice(0, 16);
    if (format === 'csv') return saveWithDialog(`hl2-telemetry-${stamp}.csv`, csvFor(h), [{ name: 'CSV', extensions: ['csv'] }]);
    const body = JSON.stringify({ exported: new Date().toISOString(), units: UNITS, metrics: h }, null, 2);
    return saveWithDialog(`hl2-telemetry-${stamp}.json`, body, [{ name: 'JSON', extensions: ['json'] }]);
  });

  ipcMain.handle('report:get', (_e, notes) => JSON.stringify(buildReport(notes), null, 2));
  ipcMain.handle('report:save', async (_e, notes) => {
    const stamp = new Date().toISOString().replace(/[:T]/g, '-').slice(0, 16);
    return saveWithDialog(`hl2-diagnostic-${stamp}.json`, JSON.stringify(buildReport(notes), null, 2), [{ name: 'JSON', extensions: ['json'] }]);
  });
}

function createWindow() {
  win = new BrowserWindow({
    width: 1500, height: 780, minWidth: 900, minHeight: 600,
    title: 'HL2 Telemetry', backgroundColor: '#070a14',
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true },
  });
  win.setMenuBarVisibility(false);
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
}

app.whenReady().then(() => {
  settings = { ...DEFAULTS, ...loadJson('settings.json', {}) };
  settings.alerts = { ...DEFAULTS.alerts, ...(settings.alerts || {}) };
  history = loadJson('history.json', {});
  registerIpc();
  createWindow();
  setInterval(tick, 200);
  setInterval(() => saveJson('history.json', history), 60000);
  client.on('error', (e) => console.error('hl2 socket error:', e.message));
  app.on('activate', () => { if (BrowserWindow.getAllWindows().length === 0) createWindow(); });
});

app.on('before-quit', () => { client.stop(); saveJson('history.json', history); });
app.on('window-all-closed', () => app.quit());
