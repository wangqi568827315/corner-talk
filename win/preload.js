'use strict';

const { contextBridge, ipcRenderer, webUtils } = require('electron');
const MarkdownIt = require('markdown-it');
const { THEMES, THEME_ORDER, resolveTheme } = require('./src/shared/themes');
const { summarize, summaryText } = require('./src/shared/web-tools');

const md = new MarkdownIt({ html: false, linkify: true, breaks: false, typographer: false });

// 代码块：语言标签 + 复制按钮 + 横向滚动，不做语法高亮着色（与 macOS 版一致）。
md.renderer.rules.fence = (tokens, idx) => {
  const token = tokens[idx];
  const info = token.info ? md.utils.unescapeAll(token.info).trim() : '';
  const lang = info.split(/\s+/g)[0] || '';
  const code = md.utils.escapeHtml(token.content.replace(/\n$/, ''));
  const langLabel = md.utils.escapeHtml(lang || '代码');
  const cls = lang ? ` class="language-${md.utils.escapeHtml(lang)}"` : '';
  return `<div class="codeblock"><div class="codehead"><span class="codelang">${langLabel}</span>`
    + '<button type="button" class="copy-code">复制代码</button></div>'
    + `<pre class="codebody"><code${cls}>${code}</code></pre></div>\n`;
};

// 不自动加载 Markdown 远程图片，仅保留占位文本。
md.renderer.rules.image = (tokens, idx) => {
  const alt = md.utils.escapeHtml(tokens[idx].content || '图片');
  return `<span class="md-image-placeholder">[图片：${alt}]</span>`;
};

function renderMarkdown(text) {
  try {
    return md.render(String(text || ''));
  } catch {
    return '';
  }
}

contextBridge.exposeInMainWorld('cornerTalk', {
  invoke: (cmd, payload) => ipcRenderer.invoke('cmd', { cmd, payload: payload || {} }),
  onState: (callback) => {
    const listener = (_event, snapshot) => callback(snapshot);
    ipcRenderer.on('state', listener);
    return () => ipcRenderer.removeListener('state', listener);
  },
  /** 流式增量补丁（只含正在生成的那条消息），避免频繁重发全量快照。 */
  onPatch: (callback) => {
    const listener = (_event, patch) => callback(patch);
    ipcRenderer.on('patch', listener);
    return () => ipcRenderer.removeListener('patch', listener);
  },
  onAsk: (callback) => {
    const listener = (_event, question) => callback(question);
    ipcRenderer.on('ui:ask', listener);
    return () => ipcRenderer.removeListener('ui:ask', listener);
  },
  answerAsk: (id, value) => ipcRenderer.send('ui:answer', { id, value }),
  onSettingsTab: (callback) => {
    const listener = (_event, tab) => callback(tab);
    ipcRenderer.on('settings:tab', listener);
    return () => ipcRenderer.removeListener('settings:tab', listener);
  },
  icon: {
    click: () => ipcRenderer.send('icon:click'),
    dragStart: () => ipcRenderer.send('icon:dragStart'),
    dragMove: () => ipcRenderer.send('icon:dragMove'),
    dragEnd: () => ipcRenderer.send('icon:dragEnd'),
    contextMenu: (x, y) => ipcRenderer.send('icon:contextMenu', { x, y }),
  },
  chat: {
    resizeStart: (edges) => ipcRenderer.send('chat:resizeStart', { edges }),
    resizeMove: (delta) => ipcRenderer.send('chat:resizeMove', { delta }),
    resizeEnd: () => ipcRenderer.send('chat:resizeEnd'),
    /** 弹窗开合上报：主进程据此在弹窗期间不因失焦自动收起聊天窗口。 */
    modal: (open) => ipcRenderer.send('ui:modal', { open: Boolean(open) }),
  },
  renderMarkdown,
  /** 联网工具摘要：搜索/阅读次数、步骤文案与来源列表（纯函数，渲染层只做展示）。 */
  summarizeWebTools: (serverToolCalls, annotations) => {
    const summary = summarize(serverToolCalls, annotations);
    return { ...summary, text: summaryText(summary) };
  },
  pathForFile: (file) => {
    try {
      return webUtils.getPathForFile(file);
    } catch {
      return '';
    }
  },
  getTheme: (themeID, prefersDark) => resolveTheme(themeID, prefersDark),
  themeInfo: THEME_ORDER.map((id) => ({ id, title: THEMES[id].title, subtitle: THEMES[id].subtitle })),
});
