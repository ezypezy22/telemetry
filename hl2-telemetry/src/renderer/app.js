'use strict';
const $ = (id) => document.getElementById(id);
const NS = 'http://www.w3.org/2000/svg';
const api = window.hl2;

const TILES = [
  { key: 'temperature', title: 'Temperature', accent: 'var(--amber)', hex: '#ffb020', colors: ['#2bffb0', '#ffb020', '#ff3b5c'], range: [10, 80], dec: 1, minSpan: 4 },
  { key: 'supply', title: 'Supply', accent: 'var(--mint)', hex: '#2bffb0', colors: ['#2bffb0', '#00e5ff'], range: [8, 16], dec: 2, minSpan: 0.5 },
  { key: 'current', title: 'PA Current', accent: 'var(--amber)', hex: '#ffb020', colors: ['#ffb020', '#ff3b5c'], range: [0, 2], dec: 2, minSpan: 0.2 },
  { key: 'dcpower', title: 'DC Input', accent: 'var(--violet)', hex: '#a64dff', colors: ['#a64dff', '#ff3dcb'], range: [0, 30], dec: 1, minSpan: 2 },
  { key: 'forward', title: 'Forward (raw)', accent: 'var(--cyan)', hex: '#00e5ff', colors: ['#00e5ff', '#3d7bff'], range: [0, 4095], dec: 0, minSpan: 50 },
  { key: 'reverse', title: 'Reflected (raw)', accent: 'var(--magenta)', hex: '#ff3dcb', colors: ['#ff3dcb', '#ff3b5c'], range: [0, 4095], dec: 0, minSpan: 50 },
];
const ROLE_NAMES = { temperature: 'Temperature', forward: 'Forward power', reverse: 'Reflected power', current: 'PA current', supply: 'Supply voltage' };

let settings = { fahrenheit: false, alerts: {} };
let windowSec = 3600;
let latest = null;
let hist = {};
let flash = { text: '', until: 0 };

// ---- units -------------------------------------------------------------------------------
const toDisplay = (key, v) => (key === 'temperature' && settings.fahrenheit ? (v * 9) / 5 + 32 : v);
const unitOf = (key) => ({ temperature: settings.fahrenheit ? '°F' : '°C', supply: 'V', current: 'A', dcpower: 'W' }[key] || '');
const fmt = (tile, v) => `${toDisplay(tile.key, v).toFixed(tile.dec)}${unitOf(tile.key) ? ' ' + unitOf(tile.key) : ''}`;

// ---- dial --------------------------------------------------------------------------------
const R = 91, C = 2 * Math.PI * R, ARC = 0.75 * C;
function makeDial(tile) {
  const svg = document.createElementNS(NS, 'svg');
  svg.setAttribute('viewBox', '0 0 210 210');
  svg.classList.add('dial');
  const stops = tile.colors.map((c, i) => `<stop offset="${(i / (tile.colors.length - 1)) * 100}%" stop-color="${c}"/>`).join('');
  let ticks = '';
  for (let i = 0; i < 28; i++) {
    const len = i % 3 === 0 ? 8 : 4;
    ticks += `<line x1="105" y1="2" x2="105" y2="${2 + len}" stroke="rgba(255,255,255,${i % 3 === 0 ? 0.55 : 0.25})" stroke-width="1.5" transform="rotate(${-135 + (i * 270) / 27} 105 105)"/>`;
  }
  svg.innerHTML = `
    <defs><linearGradient id="g-${tile.key}" x1="0" y1="0" x2="1" y2="0">${stops}</linearGradient></defs>
    <circle cx="105" cy="105" r="${R}" fill="none" stroke="rgba(255,255,255,.08)" stroke-width="12" stroke-linecap="round" stroke-dasharray="${ARC} ${C}" transform="rotate(135 105 105)"/>
    <circle class="val" cx="105" cy="105" r="${R}" fill="none" stroke="url(#g-${tile.key})" stroke-width="12" stroke-linecap="round" stroke-dasharray="0 ${C}" transform="rotate(135 105 105)" style="filter:drop-shadow(0 0 6px ${tile.hex});transition:stroke-dasharray .6s ease-out"/>
    ${ticks}
    <text class="lo" x="40" y="188" text-anchor="middle" font-size="12" fill="#8b96b0" font-family="monospace"></text>
    <text class="hi" x="170" y="188" text-anchor="middle" font-size="12" fill="#8b96b0" font-family="monospace"></text>
    <text class="txt" x="105" y="114" text-anchor="middle" font-size="27" font-weight="600" fill="#fff" font-family="monospace" style="filter:drop-shadow(0 0 6px ${tile.hex})">—</text>`;
  const val = svg.querySelector('.val'), txt = svg.querySelector('.txt'), lo = svg.querySelector('.lo'), hi = svg.querySelector('.hi');
  return {
    svg,
    set(frac, text) { val.setAttribute('stroke-dasharray', `${ARC * Math.max(0, Math.min(1, frac))} ${C}`); txt.textContent = text; },
    labels(a, b) { lo.textContent = a; hi.textContent = b; },
  };
}

// ---- tiles -------------------------------------------------------------------------------
const tileEls = {};
function buildTiles() {
  for (const tile of TILES) {
    const el = document.createElement('div');
    el.className = 'tile';
    el.style.setProperty('--accent', tile.accent);
    const name = document.createElement('div');
    name.className = 'name'; name.textContent = tile.title.toUpperCase();
    const dial = makeDial(tile);
    const canvas = document.createElement('canvas');
    const stats = document.createElement('div');
    stats.className = 'stats';
    el.append(name, dial.svg, canvas, stats);
    $('tiles').append(el);
    tileEls[tile.key] = { el, dial, canvas, stats, tile };
  }
  refreshDialLabels();
}
function refreshDialLabels() {
  for (const { dial, tile } of Object.values(tileEls)) {
    const f = (v) => String(Math.round(toDisplay(tile.key, v) * 10) / 10);
    dial.labels(f(tile.range[0]), f(tile.range[1]));
  }
}

function drawSpark(t) {
  const { canvas, tile, stats } = t;
  const w = canvas.clientWidth, h = canvas.clientHeight;
  if (!w || !h) return;
  const dpr = window.devicePixelRatio || 1;
  canvas.width = w * dpr; canvas.height = h * dpr;
  const ctx = canvas.getContext('2d');
  ctx.scale(dpr, dpr);
  const pts = (hist[tile.key] || []).map(([ts, v]) => [ts, toDisplay(tile.key, v)]);
  if (pts.length < 2) {
    ctx.fillStyle = '#5b6680'; ctx.font = '11px system-ui'; ctx.textAlign = 'center';
    ctx.fillText('collecting history…', w / 2, h / 2);
    stats.textContent = '';
    return;
  }
  const now = Date.now(), t0 = now - windowSec * 1000;
  const vals = pts.map((p) => p[1]);
  const lo0 = Math.min(...vals), hi0 = Math.max(...vals);
  const minSpan = tile.minSpan * (tile.key === 'temperature' && settings.fahrenheit ? 1.8 : 1);
  const span = Math.max(hi0 - lo0, minSpan), mid = (hi0 + lo0) / 2;
  const lo = mid - span * 0.6, hi = mid + span * 0.6;
  const X = (ts) => ((ts - t0) / (now - t0)) * w;
  const Y = (v) => h - ((v - lo) / (hi - lo)) * h;
  const gap = Math.max(60000, ((windowSec * 1000) / 240) * 3);
  const segs = [[]];
  pts.forEach((p, i) => { if (i && p[0] - pts[i - 1][0] > gap) segs.push([]); segs[segs.length - 1].push(p); });
  const grad = ctx.createLinearGradient(0, 0, 0, h);
  grad.addColorStop(0, tile.hex + '4d'); grad.addColorStop(1, tile.hex + '00');
  for (const seg of segs) {
    if (seg.length < 2) continue;
    ctx.beginPath();
    seg.forEach((p, i) => (i ? ctx.lineTo(X(p[0]), Y(p[1])) : ctx.moveTo(X(p[0]), Y(p[1]))));
    ctx.strokeStyle = tile.hex; ctx.lineWidth = 1.8; ctx.lineJoin = 'round'; ctx.stroke();
    ctx.lineTo(X(seg[seg.length - 1][0]), h); ctx.lineTo(X(seg[0][0]), h); ctx.closePath();
    ctx.fillStyle = grad; ctx.fill();
  }
  const avg = vals.reduce((a, b) => a + b, 0) / vals.length;
  const f = (v) => v.toFixed(tile.dec);
  stats.textContent = `MIN ${f(lo0)}  AVG ${f(avg)}  MAX ${f(hi0)}`;
}

// ---- chips -------------------------------------------------------------------------------
function setChip(containerId, id, label, value, detail, color) {
  const box = $(containerId);
  let el = box.querySelector(`[data-id="${id}"]`);
  if (!el) {
    el = document.createElement('div');
    el.className = 'chip'; el.dataset.id = id;
    el.innerHTML = '<div class="l"></div><div class="v"><i></i><span></span></div><div class="d"></div>';
    box.append(el);
  }
  el.style.setProperty('--c', color);
  el.querySelector('.l').textContent = label;
  el.querySelector('.v span').textContent = value;
  el.querySelector('.d').textContent = detail || '';
}
const MINT = 'var(--mint)', AMBER = 'var(--amber)', RED = 'var(--red)', CYAN = 'var(--cyan)', GREY = '#777';
const hex2 = (n) => (n == null ? '—' : n.toString(16).toUpperCase().padStart(2, '0'));
function clock(ms) {
  const s = Math.floor(ms / 1000);
  return s >= 3600 ? `${Math.floor(s / 3600)}h ${String(Math.floor((s % 3600) / 60)).padStart(2, '0')}m` : `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
}

// ---- render ------------------------------------------------------------------------------
const STATE_TEXT = { idle: 'DISCONNECTED', starting: 'CONNECTING…', streaming: 'STREAMING', stalled: 'NO DATA — RETRYING' };

function render(t) {
  const s = t.snapshot;
  const text = flash.until > Date.now() ? flash.text : `${STATE_TEXT[t.state] || t.state}${t.host ? ' · ' + t.host : ''}`;
  $('status').textContent = text;
  $('dot').className = 'dot ' + (t.state === 'streaming' ? 'ok' : t.state === 'idle' ? '' : 'warn');
  $('connect').textContent = t.state === 'idle' ? 'Connect' : 'Disconnect';

  const banner = $('banner');
  banner.hidden = t.alerts.length === 0;
  banner.replaceChildren(...t.alerts.map((a) => Object.assign(document.createElement('div'), { textContent: '⚠ ' + a.message })));

  const live = t.state === 'streaming';
  const r = t.radio;
  setChip('chips', 'radio', 'RADIO', r ? r.boardName : live ? 'Hermes Lite 2' : '—',
    r ? `gateware v${r.gateware} · ${r.address}` : s.gatewareVersion != null ? `gateware v${s.gatewareVersion}` : '', live ? CYAN : GREY);
  setChip('chips', 'state', 'STATE', !live ? '—' : s.ptt ? 'TX' : 'RX', s.dot || s.dash ? 'CW key down' : '', !live ? GREY : s.ptt ? RED : MINT);
  setChip('chips', 'adc', 'ADC', !live ? '—' : s.adcOverload ? 'OVERLOAD' : 'OK', 'input overload flag', !live ? GREY : s.adcOverload ? RED : MINT);
  setChip('chips', 'stream', 'STREAM', live ? `${t.pps} pkt/s` : '—', `${s.lost} lost of ${s.packets}`, !live ? GREY : s.lost ? AMBER : MINT);

  const x = t.tx;
  setChip('txChips', 'n', 'TRANSMISSIONS', String(x.count), 'since ' + new Date(x.since).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }), x.active ? RED : CYAN);
  setChip('txChips', 'air', 'ON-AIR TIME', clock(x.onAirMs + x.liveMs), '', CYAN);
  setChip('txChips', 'tmp', 'PEAK TEMP', x.peakTempC == null ? '—' : fmt(TILES[0], x.peakTempC), '', AMBER);
  setChip('txChips', 'cur', 'PEAK PA CURRENT', x.count ? `${x.peakCurrentA.toFixed(2)} A` : '—', '', AMBER);
  setChip('txChips', 'fwd', 'PEAK FORWARD (RAW)', x.count ? String(x.peakForwardRaw) : '—', '', CYAN);

  const values = {
    temperature: s.temperatureC, supply: s.supplyV, current: s.paCurrentA,
    dcpower: s.supplyV != null && s.paCurrentA != null ? s.supplyV * s.paCurrentA : null,
    forward: s.forwardRaw, reverse: s.reverseRaw,
  };
  const alerting = new Set(t.alerts.map((a) => a.id));
  for (const { tile, dial, el } of Object.values(tileEls)) {
    const v = values[tile.key];
    el.classList.toggle('alert', alerting.has(tile.key));
    if (v == null) { dial.set(0, '—'); continue; }
    dial.set((v - tile.range[0]) / (tile.range[1] - tile.range[0]), fmt(tile, v));
  }

  const roles = Object.fromEntries(Object.entries(t.mapping || {}).map(([role, word]) => [word, ROLE_NAMES[role]]));
  $('ainTable').tBodies[0].replaceChildren(...Object.entries(s.ain).map(([k, v], i) => row([
    `AIN${i + 1}`, v == null ? '—' : String(v), v == null ? '—' : v.toString(16).toUpperCase().padStart(3, '0'), roles[k] || '(not used)',
  ])));
  $('addrTable').tBodies[0].replaceChildren(...Object.entries(s.addresses).sort((a, b) => a[0] - b[0]).map(([a, v]) => row([
    `0x${(a << 3).toString(16).toUpperCase().padStart(2, '0')}${a <= 3 ? '' : '  (unknown)'}`, v.bytes.map(hex2).join(' '), String(v.count),
  ])));
}
function row(cells) {
  const tr = document.createElement('tr');
  for (const c of cells) tr.append(Object.assign(document.createElement('td'), { textContent: c }));
  return tr;
}

// ---- controls ----------------------------------------------------------------------------
function say(msg, ms = 5000) { flash = { text: msg, until: Date.now() + ms }; $('status').textContent = msg; }

async function refreshHistory() {
  try { hist = await api.getHistory(windowSec); } catch { return; }
  Object.values(tileEls).forEach(drawSpark);
}

async function init() {
  buildTiles();
  settings = await api.getSettings();
  $('host').value = settings.host || '';
  $('fahr').checked = settings.fahrenheit;
  $('alertsOn').checked = settings.alerts.enabled;
  $('tempMax').value = settings.alerts.tempMax;
  $('voltMin').value = settings.alerts.voltMin;
  refreshDialLabels();

  api.onTelemetry((t) => { latest = t; render(t); });
  if (settings.host) api.connect(settings.host);   // reconnect to the last radio
  setInterval(refreshHistory, 2000);
  refreshHistory();

  $('range').addEventListener('click', (e) => {
    const b = e.target.closest('button'); if (!b) return;
    windowSec = Number(b.dataset.s);
    [...$('range').children].forEach((c) => c.classList.toggle('on', c === b));
    refreshHistory();
  });
  $('fahr').addEventListener('change', async (e) => {
    settings = await api.setSettings({ fahrenheit: e.target.checked });
    refreshDialLabels(); refreshHistory(); if (latest) render(latest);
  });

  $('connect').addEventListener('click', async () => {
    if (latest && latest.state !== 'idle') { await api.disconnect(); return; }
    let host = $('host').value.trim();
    if (!host) {
      say('Looking for a radio…');
      const found = await api.discover();
      if (!found.length) { say('No radio found. Enter its IP address.'); return; }
      host = found[0].address; $('host').value = host;
    }
    say(`Connecting to ${host}…`);
    await api.connect(host);
  });
  $('discover').addEventListener('click', async () => {
    say('Searching…', 3000);
    const found = await api.discover($('host').value.trim() || undefined);
    if (!found.length) { say('No radio found. Is it on this network, and is other SDR software closed?'); return; }
    $('host').value = found[0].address;
    say(`Found ${found[0].boardName} at ${found[0].address}${found[0].busy ? ' (busy: another program is using it)' : ''}`);
  });

  $('exportSel').addEventListener('change', async (e) => {
    const v = e.target.value; e.target.value = '';
    if (!v) return;
    const path = await api.exportHistory(v.startsWith('csv') ? 'csv' : 'json', v === 'csv-view' ? windowSec : 0);
    if (path) say(`Saved ${path}`);
  });
  $('resetTx').addEventListener('click', () => api.resetTx());

  $('alertBtn').addEventListener('click', (e) => { e.stopPropagation(); $('alertPop').hidden = !$('alertPop').hidden; });
  document.addEventListener('click', (e) => { if (!e.target.closest('.pop-wrap')) $('alertPop').hidden = true; });
  const saveAlerts = async () => {
    settings = await api.setSettings({ alerts: {
      enabled: $('alertsOn').checked, tempMax: Number($('tempMax').value) || 60, voltMin: Number($('voltMin').value) || 11,
    } });
  };
  ['alertsOn', 'tempMax', 'voltMin'].forEach((id) => $(id).addEventListener('change', saveAlerts));

  $('saveReport').addEventListener('click', async () => {
    const p = await api.saveReport($('notes').value);
    $('reportMsg').textContent = p ? `Saved ${p}` : '';
  });
  $('copyReport').addEventListener('click', async () => {
    await navigator.clipboard.writeText(await api.getReport($('notes').value));
    $('reportMsg').textContent = 'Report copied to the clipboard';
  });
}
init();
