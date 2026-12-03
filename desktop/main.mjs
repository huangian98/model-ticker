import { app, BrowserWindow, Menu, Tray, clipboard, ipcMain, nativeImage, screen, shell } from 'electron';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { fetchOpenRouterDiscount, fetchSnapshot, loadStore, recordSnapshot, saveStore } from './store.mjs';
import { gateways, refreshInterval, types, validModelId } from './ui/pricing.mjs';

const directory = path.dirname(fileURLToPath(import.meta.url));
const iconPath = path.join(directory, 'ui', 'icon.png');
const tabSize = { width: 46, height: 52 };
const platform = process.platform;
const onWayland = platform === 'linux' &&
    (process.env.XDG_SESSION_TYPE === 'wayland' || Boolean(process.env.WAYLAND_DISPLAY)) &&
    app.commandLine.getSwitchValue('ozone-platform') !== 'x11';

let store;
let filename;
let tracker;
let tab;
let tray;
let sidebar = false;
let quitting = false;
let refreshing = false;
let storageIssue;
let dragOrigin;
let tabDisplayId;
const failures = {};
const openRouterDiscounts = new Map();

if (!app.requestSingleInstanceLock()) {
    app.quit();
} else {
    app.on('second-instance', showTracker);
    app.on('activate', showTracker);
    app.on('before-quit', () => { quitting = true; });
    app.whenReady().then(start).catch(error => {
        console.error(error);
        app.quit();
    });
}

function start() {
    filename = path.join(app.getPath('userData'), 'tracker.json');
    const nativeFile = platform === 'darwin'
        ? path.join(app.getPath('home'), 'Library', 'Application Support', 'Gateway Quoter', 'tracker.json')
        : undefined;
    try {
        store = loadStore(filename, nativeFile);
    } catch {
        store = loadStore(filename + '.inaccessible', nativeFile);
        storageIssue = 'Saved data is unavailable.';
    }
    registerActions();
    installMenu();

    if (!onWayland) createTab();
    if (platform !== 'darwin') installTray();
    showTracker();
    void refresh();
    setInterval(refresh, refreshInterval);

    screen.on('display-added', () => placeTab());
    screen.on('display-removed', () => placeTab());
    screen.on('display-metrics-changed', () => placeTab());
}

function createWindow(page, options) {
    const window = new BrowserWindow({
        show: false,
        icon: iconPath,
        backgroundColor: '#111923',
        ...options,
        webPreferences: {
            contextIsolation: true,
            nodeIntegration: false,
            sandbox: true,
            preload: path.join(directory, 'preload.cjs')
        }
    });
    window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    window.webContents.on('will-navigate', event => event.preventDefault());
    void window.loadFile(path.join(directory, 'ui', page));
    return window;
}

function createTab() {
    tab = createWindow('tab.html', {
        ...tabSize,
        frame: false,
        resizable: false,
        alwaysOnTop: true,
        skipTaskbar: true,
        hasShadow: false,
        title: 'Model Ticker Edge Tab'
    });
    tab.on('ready-to-show', () => {
        placeTab();
        tab.showInactive();
    });
}

function placeTab(display = activeTabDisplay()) {
    if (!tab || tab.isDestroyed()) return;
    tabDisplayId = display.id;
    const area = display.workArea;
    const inset = 10;
    const travel = Math.max(0, area.height - tabSize.height - inset * 2);
    const x = store.tab.side === 'left' ? area.x + inset : area.x + area.width - tabSize.width - inset;
    tab.setPosition(x, Math.round(area.y + inset + travel * store.tab.height));
}

function activeTabDisplay() {
    return screen.getAllDisplays().find(display => display.id === tabDisplayId) ?? screen.getPrimaryDisplay();
}

function showTracker(asSidebar = false) {
    if (!store || quitting) return;
    sidebar = asSidebar === true;
    if (!tracker || tracker.isDestroyed()) {
        tracker = createWindow('index.html', {
            width: 490,
            height: 690,
            minWidth: 360,
            minHeight: 400,
            title: 'Model Ticker'
        });
        tracker.on('close', event => {
            if (quitting) return;
            if (onWayland) {
                app.quit();
                return;
            }
            event.preventDefault();
            tracker.hide();
        });
        tracker.on('blur', () => {
            if (sidebar && tracker.isVisible()) tracker.hide();
        });
        tracker.on('ready-to-show', () => tracker.show());
    } else {
        tracker.show();
    }
    if (!onWayland) {
        tracker.setAlwaysOnTop(sidebar);
        if (sidebar && tab) {
            const area = activeTabDisplay().workArea;
            const anchor = tab.getBounds();
            const size = { width: Math.min(490, area.width - tabSize.width - 36), height: Math.min(690, area.height - 16) };
            const x = store.tab.side === 'left' ? anchor.x + anchor.width + 6 : anchor.x - size.width - 6;
            const y = Math.max(area.y + 8, Math.min(area.y + area.height - size.height - 8,
                anchor.y + Math.round((anchor.height - size.height) / 2)));
            tracker.setBounds({ ...size, x, y });
        } else {
            tracker.center();
        }
    }
    tracker.focus();
    publish();
}

function installMenu() {
    const entries = [
        { label: 'Show Model Ticker', click: () => showTracker() },
        ...(!onWayland ? [{ label: 'Reset Edge Tab Position', click: resetTab }] : []),
        { type: 'separator' },
        { role: 'quit' }
    ];
    Menu.setApplicationMenu(Menu.buildFromTemplate([
        { label: 'Model Ticker', submenu: entries },
        { role: 'editMenu' },
        { role: 'viewMenu' }
    ]));
    return entries;
}

function installTray() {
    try {
        tray = new Tray(nativeImage.createFromPath(iconPath).resize({ width: 24 }));
        tray.setToolTip('Model Ticker');
        tray.setContextMenu(Menu.buildFromTemplate([
            { label: 'Show Model Ticker', click: () => showTracker() },
            ...(!onWayland ? [{ label: 'Reset Edge Tab Position', click: resetTab }] : []),
            { type: 'separator' },
            { label: 'Quit Model Ticker', click: () => app.quit() }
        ]));
        tray.on('click', () => showTracker());
    } catch (error) {
        console.warn('Desktop tray unavailable:', error.message);
    }
}

function resetTab() {
    if (!tab) return;
    store.tab = { side: 'right', height: 0.5 };
    const display = tracker?.isVisible() ? screen.getDisplayMatching(tracker.getBounds()) : activeTabDisplay();
    placeTab(display);
    tab.showInactive();
    persist();
}

function registerActions() {
    function trackerAction(name, action) {
        ipcMain.handle(name, (event, ...args) => {
            if (!validSender(event, tracker)) return;
            return action(...args);
        });
    }
    function tabAction(name, action) {
        ipcMain.on(name, event => {
            if (validSender(event, tab)) action();
        });
    }
    trackerAction('state', () => viewState());
    trackerAction('refresh', refresh);
    trackerAction('hide', () => {
        if (onWayland) app.quit();
        else tracker.hide();
    });
    trackerAction('reset-tab', resetTab);
    trackerAction('copy', id => {
        if (hasModel(id)) clipboard.writeText(id);
    });
    trackerAction('openrouter-discount', id => {
        if (!validModelId(id) || !store.snapshots.openRouter?.models[id]) return false;
        const cached = openRouterDiscounts.get(id);
        if (cached && Date.now() - cached.date < refreshInterval) return cached.result;
        const result = fetchOpenRouterDiscount(id).catch(() => false);
        openRouterDiscounts.set(id, { date: Date.now(), result });
        return result;
    });
    trackerAction('favourite', id => {
        if (!hasModel(id)) return;
        if (Object.hasOwn(store.favourites, id)) delete store.favourites[id];
        else {
            const model = Object.values(store.snapshots).find(snapshot => snapshot.models[id])?.models[id];
            if (!model) return;
            store.favourites[id] = model.name;
        }
        persist();
    });
    trackerAction('settings', (name, value) => {
        if (name === 'hideFree' && typeof value === 'boolean') store.hideFree = value;
        else if (name === 'selectedType' && Object.hasOwn(types, value)) store.selectedType = value;
        else if (name === 'mix' && validMix(value)) store.mix = { input: value.input, output: value.output };
        else return;
        persist();
    });
    trackerAction('listing', (gateway, id) => {
        if (!Object.hasOwn(gateways, gateway) || !hasModel(id)) return;
        const url = gateway === 'openRouter'
            ? 'https://openrouter.ai/' + id.split('/').map(encodeURIComponent).join('/')
            : 'https://portal.nousresearch.com/models';
        return shell.openExternal(url);
    });
    tabAction('toggle', () => {
        if (sidebar && tracker?.isVisible()) tracker.hide();
        else showTracker(true);
    });
    tabAction('drag-start', () => {
        const cursor = screen.getCursorScreenPoint();
        const [x, y] = tab.getPosition();
        dragOrigin = { x: cursor.x - x, y: cursor.y - y };
        if (sidebar) tracker?.hide();
    });
    tabAction('drag-move', () => {
        if (!dragOrigin) return;
        const cursor = screen.getCursorScreenPoint();
        tab.setPosition(cursor.x - dragOrigin.x, cursor.y - dragOrigin.y);
    });
    tabAction('drag-end', () => {
        if (!dragOrigin) return;
        dragOrigin = undefined;
        const cursor = screen.getCursorScreenPoint();
        const display = screen.getDisplayNearestPoint(cursor);
        const area = display.workArea;
        const [, y] = tab.getPosition();
        const travel = Math.max(1, area.height - tabSize.height - 20);
        store.tab = {
            side: cursor.x < area.x + area.width / 2 ? 'left' : 'right',
            height: Math.max(0, Math.min(1, (y - area.y - 10) / travel))
        };
        placeTab(display);
        persist();
    });
}

function validSender(event, expected) {
    return expected && !expected.isDestroyed() && event.sender === expected.webContents &&
        event.senderFrame === expected.webContents.mainFrame;
}

function validMix(mix) {
    return mix && [mix.input, mix.output].every(value =>
        Number.isSafeInteger(value) && value >= 0 && value <= 10_000_000) && (mix.input > 0 || mix.output > 0);
}

function hasModel(id) {
    return validModelId(id) && (Object.hasOwn(store.favourites, id) ||
        Object.values(store.snapshots).some(snapshot => Object.hasOwn(snapshot.models, id)));
}

function viewState() {
    return { ...store, failures, storageIssue, refreshing, sidebar, onWayland };
}

function publish() {
    if (tracker && !tracker.isDestroyed() && !tracker.webContents.isLoadingMainFrame()) {
        tracker.webContents.send('state-updated', viewState());
    }
}

function persist() {
    try {
        saveStore(filename, store);
        storageIssue = undefined;
    } catch {
        storageIssue = 'Saved prices and preferences could not be written.';
    }
    publish();
}

async function refresh() {
    if (refreshing || quitting) return;
    refreshing = true;
    publish();
    await Promise.all(Object.keys(gateways).map(async gateway => {
        try {
            recordSnapshot(store, gateway, await fetchSnapshot(gateway));
            delete failures[gateway];
            persist();
        } catch (error) {
            failures[gateway] = error.message;
        }
    }));
    refreshing = false;
    publish();
}
