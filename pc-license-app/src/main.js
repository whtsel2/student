'use strict';

const path = require('node:path');
const { app, BrowserWindow, clipboard, dialog, ipcMain } = require('electron');
const { issueBundle } = require('./bundle');
const { createIdentity, issuerStatus, unlockIdentity } = require('./issuer');
const { parseRegistrationCode } = require('./protocol');

let window;
let videoPath;
let slidePaths = [];
let destinationPath;
let issuing = false;

function openWindow() {
  window = new BrowserWindow({
    width: 1320, height: 880, minWidth: 1000, minHeight: 690,
    backgroundColor: '#f5f5f1',
    title: 'Student · License Desk',
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
    },
  });
  window.setMenuBarVisibility(false);
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', (event) => event.preventDefault());
  window.loadFile(path.join(__dirname, 'renderer', 'index.html'));
}

function requireIdle() {
  if (issuing) throw new Error('Please wait for the current course to finish.');
}

app.whenReady().then(() => {
  ipcMain.handle('identity:status', () => issuerStatus(app.getPath('userData')));
  ipcMain.handle('identity:create', (_event, passphrase) => createIdentity(app.getPath('userData'), passphrase));
  ipcMain.handle('registration:inspect', (_event, code) => ({ deviceId: parseRegistrationCode(code).deviceId }));
  ipcMain.handle('clipboard:copy', (_event, text) => {
    if (typeof text !== 'string' || text.length > 2048) throw new Error('Text is too long to copy.');
    clipboard.writeText(text);
  });
  ipcMain.handle('file:video', async () => {
    requireIdle();
    const choice = await dialog.showOpenDialog(window, {
      title: 'Select the course video', properties: ['openFile'],
      filters: [{ name: 'MP4 video', extensions: ['mp4'] }],
    });
    if (!choice.canceled) videoPath = choice.filePaths[0];
    return videoPath ? { path: videoPath, name: path.basename(videoPath) } : null;
  });
  ipcMain.handle('file:slides', async () => {
    requireIdle();
    const choice = await dialog.showOpenDialog(window, {
      title: 'Add slide images in presentation order', properties: ['openFile', 'multiSelections'],
      filters: [{ name: 'Slide images', extensions: ['png', 'jpg', 'jpeg', 'webp'] }],
    });
    if (choice.canceled) return [];
    return choice.filePaths.map((filePath) => {
      let index = slidePaths.indexOf(filePath);
      if (index < 0) {
        index = slidePaths.length;
        slidePaths.push(filePath);
      }
      return { index, path: filePath, name: path.basename(filePath) };
    });
  });
  ipcMain.handle('file:destination', async (_event, suggestedName) => {
    requireIdle();
    const filename = typeof suggestedName === 'string' && /^[a-z0-9_-]{1,64}\.stcourse$/.test(suggestedName)
      ? suggestedName : 'new-course.stcourse';
    const choice = await dialog.showSaveDialog(window, {
      title: 'Save encrypted course file', defaultPath: filename,
      filters: [{ name: 'Student course', extensions: ['stcourse'] }],
    });
    if (!choice.canceled && choice.filePath) {
      destinationPath = /\.stcourse$/i.test(choice.filePath) ? choice.filePath : `${choice.filePath}.stcourse`;
    }
    return destinationPath || null;
  });
  ipcMain.handle('course:issue', async (event, request) => {
    requireIdle();
    if (!request || !Array.isArray(request.slides) || !videoPath || !destinationPath) {
      throw new Error('Choose a video, slide images and a destination first.');
    }
    const seen = new Set();
    const slides = request.slides.map((item) => {
      if (!Number.isInteger(item.index) || item.index < 0 || item.index >= slidePaths.length ||
          seen.has(item.index)) throw new Error('Invalid slide selection.');
      seen.add(item.index);
      return { path: slidePaths[item.index], atMs: item.atMs };
    });
    issuing = true;
    let lastUpdate = 0;
    try {
      const privateKey = await unlockIdentity(app.getPath('userData'), request.passphrase);
      const result = await issueBundle({
        registrationCode: request.registrationCode,
        courseId: request.courseId,
        title: request.title,
        expiryDate: request.expiryDate,
        videoPath, slides, destinationPath,
      }, privateKey, (progress) => {
        const now = Date.now();
        if ((now - lastUpdate > 120 || progress.fraction >= 1) && !event.sender.isDestroyed()) {
          event.sender.send('course:progress', progress);
          lastUpdate = now;
        }
      });
      destinationPath = undefined;
      return result;
    } finally {
      issuing = false;
    }
  });
  openWindow();
  app.on('activate', () => { if (BrowserWindow.getAllWindows().length === 0) openWindow(); });
});

app.on('window-all-closed', () => { if (process.platform !== 'darwin') app.quit(); });
