'use strict';

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('licenseDesk', Object.freeze({
  issuerStatus: () => ipcRenderer.invoke('identity:status'),
  createIdentity: (passphrase) => ipcRenderer.invoke('identity:create', passphrase),
  inspectRegistration: (code) => ipcRenderer.invoke('registration:inspect', code),
  copyText: (text) => ipcRenderer.invoke('clipboard:copy', text),
  selectVideo: () => ipcRenderer.invoke('file:video'),
  selectSlides: () => ipcRenderer.invoke('file:slides'),
  selectDestination: (name) => ipcRenderer.invoke('file:destination', name),
  issueCourse: (request) => ipcRenderer.invoke('course:issue', request),
  onProgress: (callback) => {
    const listener = (_event, data) => callback(data);
    ipcRenderer.on('course:progress', listener);
    return () => ipcRenderer.removeListener('course:progress', listener);
  },
}));
