'use strict';
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('hl2', {
  getSettings: () => ipcRenderer.invoke('settings:get'),
  setSettings: (patch) => ipcRenderer.invoke('settings:set', patch),
  discover: (host) => ipcRenderer.invoke('hl2:discover', host),
  connect: (host) => ipcRenderer.invoke('hl2:connect', host),
  disconnect: () => ipcRenderer.invoke('hl2:disconnect'),
  getHistory: (seconds) => ipcRenderer.invoke('history:get', seconds),
  resetTx: () => ipcRenderer.invoke('tx:reset'),
  exportHistory: (format, seconds) => ipcRenderer.invoke('export:history', { format, seconds }),
  getReport: (notes) => ipcRenderer.invoke('report:get', notes),
  saveReport: (notes) => ipcRenderer.invoke('report:save', notes),
  onTelemetry: (fn) => ipcRenderer.on('telemetry', (_e, data) => fn(data)),
});
