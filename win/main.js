'use strict';

const fs = require('fs');
const path = require('path');
const {
  app, ipcMain, safeStorage, nativeImage, clipboard, dialog, shell, Menu,
} = require('electron');
const { ChatStore } = require('./src/main/store');
const { Prefs } = require('./src/main/prefs');
const { SecretStore, createSafeStorageCodec } = require('./src/main/secrets');
const { AttachmentStore } = require('./src/main/attachments');
const { AppState } = require('./src/main/state');
const { WindowCoordinator } = require('./src/main/windows');
const { createCommandHandler } = require('./src/main/commands');
const { errorText } = require('./src/shared/errors');

const APP_ID = 'local.cornertalk.CornerTalk';
app.setName('CornerTalk');
app.setAppUserModelId(APP_ID);

const gotLock = app.requestSingleInstanceLock();
if (!gotLock) {
  app.quit();
} else {
  bootstrap();
}

function bootstrap() {
  let coordinator = null;
  let state = null;
  let store = null;
  let quitting = false;

  const codec = createSafeStorageCodec(safeStorage);

  const clipboardAdapter = {
    readImage: () => clipboard.readImage(),
    readFiles: () => {
      try {
        const raw = clipboard.readBuffer('FileNameW');
        if (!raw || !raw.length) return [];
        return raw.toString('ucs2').split('\0').filter(Boolean);
      } catch {
        return [];
      }
    },
    readText: () => clipboard.readText(),
    writeText: (text) => clipboard.writeText(String(text)),
  };

  const dialogs = {
    async pickImageFiles() {
      if (!coordinator || !coordinator.chatWindow) return [];
      coordinator.modalCount += 1;
      try {
        const result = await dialog.showOpenDialog(coordinator.chatWindow, {
          title: '选择图片',
          properties: ['openFile', 'multiSelections'],
          filters: [{ name: '图片', extensions: ['png', 'jpg', 'jpeg', 'bmp', 'gif', 'webp'] }],
        });
        return result.canceled ? [] : result.filePaths;
      } finally {
        coordinator.modalCount -= 1;
      }
    },
    async saveTextFile(defaultName, content) {
      if (!coordinator || !coordinator.chatWindow) return { saved: false };
      coordinator.modalCount += 1;
      try {
        const result = await dialog.showSaveDialog(coordinator.chatWindow, {
          title: '导出为 Markdown',
          defaultPath: path.join(app.getPath('documents'), defaultName),
          filters: [{ name: 'Markdown', extensions: ['md'] }],
        });
        if (result.canceled || !result.filePath) return { saved: false };
        fs.writeFileSync(result.filePath, content, 'utf8');
        return { saved: true, path: result.filePath };
      } finally {
        coordinator.modalCount -= 1;
      }
    },
  };

  function computeLoginStatus() {
    let openAtLogin = false;
    if (app.isPackaged) {
      try {
        const info = app.getLoginItemSettings({ path: process.execPath, args: ['--autostart'] });
        openAtLogin = Boolean(info.openAtLogin || info.executableWillLaunchAtLogin);
      } catch {
        openAtLogin = false;
      }
    }
    let message;
    if (!app.isPackaged) message = '当前为开发运行模式，登录启动需打包为 CornerTalk.exe 后开启。';
    else if (openAtLogin) message = '系统已注册登录项，登录 Windows 后将自动启动 CornerTalk。';
    else message = '开启后登录 Windows 时将自动启动 CornerTalk（仅显示悬浮图标）。';
    return { openAtLogin, supported: app.isPackaged, message };
  }

  function setLogin(enabled) {
    if (!app.isPackaged) throw new Error('请使用打包后的 CornerTalk.exe 开启登录启动。');
    app.setLoginItemSettings({
      openAtLogin: enabled, path: process.execPath, args: ['--autostart'], enabled,
    });
    state.setLoginStatus(computeLoginStatus());
  }

  async function quitApp() {
    if (quitting) return;
    quitting = true;
    try { if (state) await state.shutdown(); } catch { /* 忽略 */ }
    try { if (store) store.close(); } catch { /* 忽略 */ }
    if (coordinator) coordinator.prepareQuit();
    app.quit();
  }

  function extractPayload(argv) {
    for (let i = 0; i < argv.length; i += 1) {
      const arg = String(argv[i] || '');
      if (arg === '--send' && argv[i + 1]) return { sendText: argv[i + 1] };
      if (arg.startsWith('--send-text=')) return { sendText: arg.slice('--send-text='.length) };
      if (arg === '--new') return { newConversation: true };
      if (arg === '--toggle') return { toggle: true };
      if (arg.startsWith('cornertalk://')) {
        try {
          const url = new URL(arg);
          const text = url.searchParams.get('text');
          if (text) return { sendText: text };
          if (url.hostname === 'new' || url.pathname.includes('new')) return { newConversation: true };
          return { show: true };
        } catch {
          return { show: true };
        }
      }
    }
    return null;
  }

  function applyPayload(payload, fromSecondInstance) {
    if (!payload) {
      if (fromSecondInstance) coordinator.showChat();
      return;
    }
    if (payload.sendText) {
      state.receiveServiceText(payload.sendText);
      state.emit();
      coordinator.showChat();
    } else if (payload.newConversation) {
      Promise.resolve(state.newConversation()).then(() => {
        state.emit();
        coordinator.showChat();
      });
    } else if (payload.toggle) {
      coordinator.toggleChat();
    } else {
      coordinator.showChat();
    }
  }

  app.on('second-instance', (_event, argv) => {
    applyPayload(extractPayload(argv), true);
  });

  app.whenReady().then(async () => {
    Menu.setApplicationMenu(null);
    const userData = app.getPath('userData');
    fs.mkdirSync(userData, { recursive: true });

    const resourcesDir = path.join(__dirname, 'resources');
    const iconPath = path.join(resourcesDir, 'AppIcon.png');
    const icoPath = path.join(resourcesDir, 'AppIcon.ico');

    try {
      store = new ChatStore({ appDataDir: userData });
    } catch (error) {
      dialog.showErrorBox('CornerTalk 无法启动', `无法打开本地数据：${errorText(error)}`);
      app.exit(1);
      return;
    }
    const prefs = new Prefs(path.join(userData, 'preferences.json'));
    const secrets = new SecretStore({ filePath: path.join(userData, 'secrets.json'), codec });
    const attachments = new AttachmentStore({ directory: path.join(userData, 'attachments'), nativeImage });

    state = new AppState({
      store,
      prefs,
      secrets,
      attachments,
      clipboard: clipboardAdapter,
      dialogs,
      askUI: (question) => coordinator.askChat(question),
      onState: (snapshot) => coordinator?.broadcastState(snapshot),
      // 聊天窗与设置窗都收起时不构造全量快照，只推图标状态（长时间挂机的关键）。
      canBroadcast: () => Boolean(coordinator && coordinator.hasVisibleConsumers()),
      onIconState: () => coordinator?.sendIconState(),
      onPatch: (patch) => coordinator?.broadcastPatch(patch),
      onOpenSettings: (tab) => coordinator?.openSettings(tab),
      onHide: () => coordinator?.hideChat(),
      onShortcutChange: () => coordinator?.registerShortcut(),
      onThemeChange: () => coordinator?.applyTheme(),
      onResetIconPosition: () => coordinator?.resetIconPosition(),
      onLayoutChange: () => coordinator?.positionChat(),
      version: app.getVersion(),
    });

    coordinator = new WindowCoordinator({
      state,
      prefs,
      isPackaged: app.isPackaged,
      iconPath,
      trayIconPath: fs.existsSync(icoPath) ? icoPath : iconPath,
      preloadPath: path.join(__dirname, 'preload.js'),
      rendererDir: path.join(__dirname, 'src', 'renderer'),
    });
    coordinator.onQuitRequest = () => quitApp();

    const commandHandler = createCommandHandler(state, {
      pickImageFiles: () => dialogs.pickImageFiles(),
      openExternal: (url) => shell.openExternal(url),
      setLogin,
      openLoginSettings: () => shell.openExternal('ms-settings:startupapps'),
      openDataFolder: () => shell.openPath(userData),
    });
    ipcMain.handle('cmd', commandHandler);

    coordinator.createWindows();
    coordinator.registerShortcut();
    state.setLoginStatus(computeLoginStatus());

    try {
      if (app.isPackaged) app.setAsDefaultProtocolClient('cornertalk');
      else app.setAsDefaultProtocolClient('cornertalk', process.execPath, [path.resolve(process.argv[1])]);
    } catch { /* 协议注册失败不影响使用 */ }

    await state.load();
    const startupPayload = extractPayload(process.argv);
    if (startupPayload) applyPayload(startupPayload, false);
  });

  app.on('window-all-closed', () => {
    // 托盘常驻应用：关闭窗口不退出，由托盘菜单或设置退出。
  });

  app.on('before-quit', (event) => {
    if (quitting) return;
    event.preventDefault();
    quitApp();
  });

  app.on('activate', () => {
    if (coordinator) coordinator.showChat();
  });
}
