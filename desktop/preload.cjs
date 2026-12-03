const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('ticker', {
    state: () => ipcRenderer.invoke('state'),
    onState: listener => ipcRenderer.on('state-updated', (_event, state) => listener(state)),
    refresh: () => ipcRenderer.invoke('refresh'),
    hide: () => ipcRenderer.invoke('hide'),
    resetTab: () => ipcRenderer.invoke('reset-tab'),
    copy: id => ipcRenderer.invoke('copy', id),
    openRouterDiscount: id => ipcRenderer.invoke('openrouter-discount', id),
    favourite: id => ipcRenderer.invoke('favourite', id),
    settings: (key, value) => ipcRenderer.invoke('settings', key, value),
    listing: (gateway, id) => ipcRenderer.invoke('listing', gateway, id),
    toggle: () => ipcRenderer.send('toggle'),
    dragStart: () => ipcRenderer.send('drag-start'),
    dragMove: () => ipcRenderer.send('drag-move'),
    dragEnd: () => ipcRenderer.send('drag-end')
});
