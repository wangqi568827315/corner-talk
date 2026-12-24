/* 聊天气泡渲染层：只做展示与发命令，全部业务状态由主进程 AppState 推送 */
(function () {
  'use strict';

  const api = window.cornerTalk;
  const { esc, invoke, icon, mark, getImage, formatDay } = window.CT;
  const $ = (id) => document.getElementById(id);

  const els = {
    panel: $('panel'), app: $('app'), sidebar: $('sidebar'), convList: $('convList'), sideFoot: $('sideFoot'),
    searchInput: $('searchInput'), searchClear: $('searchClear'), searchIcon: $('searchIcon'),
    btnNewSide: $('btnNewSide'), btnPin: $('btnPin'), btnSidebar: $('btnSidebar'), btnNew: $('btnNew'),
    btnExport: $('btnExport'), exportMenu: $('exportMenu'), btnSettings: $('btnSettings'), btnHide: $('btnHide'),
    headerMark: $('headerMark'), modelBar: $('modelBar'), btnModel: $('btnModel'), modelMenu: $('modelMenu'), convTitle: $('convTitle'),
    content: $('content'), welcome: $('welcome'), welcomeInner: $('welcomeInner'), transcript: $('transcript'),
    messages: $('messages'), loading: $('loading'), noticeBar: $('noticeBar'),
    composer: $('composer'), composerBox: $('composerBox'), slashMenu: $('slashMenu'), attachStrip: $('attachStrip'),
    editor: $('editor'), toolbar: $('toolbar'), footer: $('footer'), drawerBackdrop: $('drawerBackdrop'),
    modalLayer: $('modalLayer'),
  };

  const STATUS_TITLES = {
    generating: '正在回答', complete: '已完成', failed: '回答失败', cancelled: '已停止', interrupted: '上次回答中断',
  };
  const MAX_ATTACHMENTS = 4;

  let state = null;
  let prev = {
    selectedID: null, focusRequest: -1, searchFocusRequest: 0, modelMenuRequest: 0,
    messageCount: -1, lastLen: 0, draft: '', notice: '', welcomeSig: '', sidebarSig: '', stripSig: '',
    toolbarHTML: '', footerText: '', modelBarSig: '', modelMenuSig: '', seq: 0,
  };
  let stickToBottom = true;
  const reasoningOverride = new Map();
  let contextMenuEl = null;
  let modalCleanup = null;
  // 是否已向主进程上报「弹窗打开中」（避免重复加减计数）。
  let modalNotified = false;

  function notifyModal(open) {
    if (modalNotified === open) return;
    modalNotified = open;
    try { api.chat.modal(open); } catch { /* 忽略 */ }
  }

  // 斜杠指令浮层（纯界面状态）
  let slashMatches = [];
  let slashSelection = 0;
  let dismissedSlashDraft = null;

  // ================= 初始化静态图标 =================
  els.headerMark.innerHTML = mark(28, 'var(--accent)');
  els.btnNewSide.innerHTML = icon('message-pencil', 13);
  els.searchIcon.innerHTML = icon('search', 12);
  els.searchClear.innerHTML = icon('xmark', 12);
  els.searchClear.classList.remove('hidden');
  els.sideFoot.innerHTML = `${icon('drive', 11)}<span>仅保存在这台电脑</span>`;

  // ================= 主题 =================
  function applyThemeFromState() {
    window.CT.applyTheme(state.theme);
    document.body.style.setProperty('--text-scale', String(state.textScale || 1));
  }
  window.addEventListener('ct-theme', () => {
    if (!state) return;
    applyThemeFromState();
    renderMessagesForce();
  });

  // ================= 主入口：状态推送 =================
  function applyState(snapshot) {
    // 已经落后于补丁的旧快照直接丢弃，避免界面回退。
    if (snapshot && snapshot.seq && prev.seq && snapshot.seq < prev.seq) return;
    if (snapshot && snapshot.seq) prev.seq = snapshot.seq;
    const before = state;
    const prevCount = prev.messageCount;
    const prevSelected = prev.selectedID;
    const prevLen = prev.lastLen;
    state = snapshot;

    if (before && before.theme !== state.theme) applyThemeFromState();
    if (!before) applyThemeFromState();
    else document.body.style.setProperty('--text-scale', String(state.textScale || 1));

    renderHeader();
    renderModelBar();
    renderSidebar();
    renderContent();
    renderNotice();
    renderComposer();
    renderFooter();
    handleFocusRequests();

    const last = state.messages[state.messages.length - 1];
    const lastLen = last ? (last.content || '').length + (last.reasoning || '').length : 0;
    handleScroll(prevCount, prevSelected, prevLen, lastLen);

    prev.messageCount = state.messages.length;
    prev.selectedID = state.selectedID;
    prev.lastLen = lastLen;
    prev.draft = state.draft;
  }

  api.onState(applyState);
  // 流式生成期间主进程只推「正在生成的那条消息」补丁，不必每 40ms 重发整个会话与消息列表。
  api.onPatch((patch) => {
    if (!state || !patch || !patch.message) return;
    if (patch.seq && prev.seq && patch.seq <= prev.seq) return; // 过期补丁
    if (patch.seq) prev.seq = patch.seq;
    const index = state.messages.findIndex((item) => item.id === patch.message.id);
    const messages = state.messages.slice();
    if (index >= 0) messages[index] = patch.message;
    else messages.push(patch.message);
    state = {
      ...state,
      messages,
      contextUsage: patch.contextUsage || state.contextUsage,
      activeConversationID: patch.activeConversationID ?? state.activeConversationID,
      isGenerating: patch.isGenerating ?? state.isGenerating,
      isCurrentGenerating: patch.isCurrentGenerating ?? state.isCurrentGenerating,
    };
    renderHeader();
    renderModelBar();
    renderContent();
    renderNotice();
    renderComposer();
    renderFooter();
    const last = state.messages[state.messages.length - 1];
    const lastLen = last ? (last.content || '').length + (last.reasoning || '').length : 0;
    handleScroll(prev.messageCount, prev.selectedID, prev.lastLen, lastLen);
    prev.messageCount = state.messages.length;
    prev.lastLen = lastLen;
  });
  // 启动时主动拉一次，避免主进程在渲染层注册监听之前推送的那一帧被漏掉（表现为界面空白）。
  invoke('ui:getState').then((result) => {
    if (!state && result && result.ok && result.data) applyState(result.data);
  });

  // ================= 顶栏 =================
  function renderHeader() {
    els.btnPin.innerHTML = icon(state.isPinned ? 'pin-fill' : 'pin', 12);
    els.btnPin.classList.toggle('active', state.isPinned);
    els.btnPin.title = state.isPinned ? '取消固定（Ctrl+Shift+P）' : '图钉固定窗口（Ctrl+Shift+P）';
    els.btnSidebar.innerHTML = icon('sidebar', 13);
    els.btnSidebar.classList.toggle('active', state.sidebarVisible);
    els.btnNew.innerHTML = icon('plus', 13);
    els.btnExport.innerHTML = icon('share', 12);
    els.btnSettings.innerHTML = icon('sliders', 13);
    els.btnHide.innerHTML = icon('minus', 13);
  }

  // ================= 模型栏 =================
  const UNAVAILABLE_TEXT = {
    modelDisabled: '模型已停用',
    providerDisabled: '服务商已停用',
    providerMissing: '服务商已不存在',
    missingKey: '未配置 API Key',
    modelMissing: '模型已删除',
  };

  function availabilityOf(model) {
    if (!model) return { usable: false, reason: 'modelMissing' };
    return (state.modelAvailability && state.modelAvailability[model.id]) || { usable: true, reason: 'ok' };
  }

  function fixActionFor(model, info) {
    const provider = state.providers.find((item) => item.id === model.providerID);
    switch (info.reason) {
      case 'modelDisabled': return { kind: 'enable-model', id: model.id, label: '启用' };
      case 'providerDisabled': return provider ? { kind: 'enable-provider', id: provider.id, label: '启用服务商' } : null;
      case 'missingKey': return { kind: 'open-providers', id: provider?.id || '', label: '去配置' };
      case 'providerMissing': return { kind: 'open-models', id: '', label: '管理' };
      default: return null;
    }
  }

  function renderModelBar() {
    const model = state.selectedModel;
    const info = availabilityOf(model);
    const unusable = Boolean(model) && !info.usable;
    // 流式生成期间状态每 40ms 推一次：签名没变就不重建 DOM，
    // 否则按下与松开之间按钮被替换，click 会丢（表现为「点了没反应」）。
    const sig = JSON.stringify([
      model ? model.id : null, model ? model.name : null, model ? model.supportsVision : null,
      unusable, info.reason, state.isCurrentGenerating, state.messages.length === 0,
      state.selectedConversation ? state.selectedConversation.title : '',
    ]);
    if (sig !== prev.modelBarSig) {
      prev.modelBarSig = sig;
      els.btnModel.innerHTML = `<span class="dot"></span><span class="model-name">${esc(model ? model.name : '选择模型')}</span>`
        + (unusable ? `<span class="warn">${icon('info', 10)}</span>` : '')
        + (model && model.supportsVision ? `<span class="eye">${icon('eye', 9)}</span>` : '')
        + `<span class="chev">${icon('chevron-down', 9)}</span>`;
      els.btnModel.classList.toggle('warn', unusable);
      els.btnModel.title = unusable ? `${UNAVAILABLE_TEXT[info.reason] || '不可用'}：点击查看原因或一键修复` : '切换模型（Ctrl+M）';
      els.btnModel.disabled = state.isCurrentGenerating;
      els.convTitle.textContent = state.messages.length === 0 ? '一段新的开始' : (state.selectedConversation?.title || '');
    }
    if (!els.modelMenu.classList.contains('hidden')) renderModelMenu();
  }

  function renderModelMenu() {
    const selectedID = state.selectedModel?.id;
    const menuSig = JSON.stringify([
      selectedID, state.isCurrentGenerating,
      state.models.map((model) => [model.id, model.name, model.enabled, model.supportsVision]),
      state.providers.map((provider) => [provider.id, provider.enabled]),
      state.modelAvailability,
    ]);
    if (menuSig === prev.modelMenuSig) return;
    prev.modelMenuSig = menuSig;
    const rows = state.models.map((model) => {
      const info = availabilityOf(model);
      if (info.usable) {
        return `<button class="menu-item" data-model-id="${esc(model.id)}">
          <span>${esc(model.name)}</span>
          ${model.supportsVision ? `<span class="mi-eye">${icon('eye', 9)}</span>` : ''}
          ${model.id === selectedID ? `<span class="mi-check">${icon('check', 10)}</span>` : ''}
        </button>`;
      }
      const fix = fixActionFor(model, info);
      return `<div class="menu-item off">
        <span class="mi-name">${esc(model.name)}</span>
        <span class="mi-reason">${esc(UNAVAILABLE_TEXT[info.reason] || '不可用')}</span>
        ${fix ? `<button class="mi-fix" data-model-fix="${esc(fix.kind)}" data-target-id="${esc(fix.id)}">${esc(fix.label)}</button>` : ''}
      </div>`;
    }).join('');
    els.modelMenu.innerHTML = `${rows || '<div class="menu-item muted">还没有模型，先到设置里添加</div>'}
      <div class="menu-sep"></div>
      <button class="menu-item muted" data-model-manage="1">管理模型…</button>`;
  }

  function openModelMenu() {
    if (!state || state.isCurrentGenerating) return;
    renderModelMenu();
    els.modelMenu.classList.remove('hidden');
  }

  els.btnModel.addEventListener('click', () => {
    if (els.modelMenu.classList.contains('hidden')) openModelMenu();
    else els.modelMenu.classList.add('hidden');
  });

  els.modelMenu.addEventListener('click', (event) => {
    const manage = event.target.closest('[data-model-manage]');
    if (manage) {
      els.modelMenu.classList.add('hidden');
      invoke('ui:openSettings', { tab: 'models' });
      return;
    }
    const fix = event.target.closest('[data-model-fix]');
    if (fix) {
      els.modelMenu.classList.add('hidden');
      const kind = fix.dataset.modelFix;
      const targetID = fix.dataset.targetId;
      if (kind === 'enable-model') invoke('settings:setModelEnabled', { id: targetID, enabled: true });
      else if (kind === 'enable-provider') invoke('settings:setProviderEnabled', { id: targetID, enabled: true });
      else if (kind === 'open-providers') invoke('ui:openSettings', { tab: 'providers' });
      else invoke('ui:openSettings', { tab: 'models' });
      return;
    }
    const item = event.target.closest('[data-model-id]');
    if (!item) return;
    const id = item.dataset.modelId;
    els.modelMenu.classList.add('hidden');
    if (id === state.selectedModel?.id) return;
    const model = state.models.find((entry) => entry.id === id);
    if (!model || !availabilityOf(model).usable) return;
    if (state.messages.length === 0) invoke('ui:switchModel', { id, newSession: false });
    else openModelSwitchModal(model);
  });

  function openModelSwitchModal(model) {
    openModal(`<div class="sheet">
      <h3 class="sheet-title">切换到${esc(model.name)}</h3>
      <p class="sheet-text">继续会把最近的完整对话发送给新的模型；新建不会携带已有消息。</p>
      <div class="sheet-actions">
        <button class="plain-btn" data-modal-close>取消</button>
        <span class="spacer"></span>
        <button class="ghost-btn" id="msNew">新建对话</button>
        <button class="primary-btn" id="msContinue">继续已有上下文</button>
      </div>
    </div>`);
    $('msNew').addEventListener('click', () => { closeModal(); invoke('ui:switchModel', { id: model.id, newSession: true }); });
    $('msContinue').addEventListener('click', () => { closeModal(); invoke('ui:switchModel', { id: model.id, newSession: false }); });
  }

  // ================= 侧栏 =================
  function updateDrawerMode() {
    if (!state) return;
    els.app.classList.toggle('sidebar-open', Boolean(state.sidebarVisible));
    const drawer = state.sidebarVisible && els.panel.clientWidth <= 500;
    els.app.classList.toggle('drawer-mode', drawer);
    els.drawerBackdrop.classList.toggle('hidden', !drawer);
  }

  function renderSidebar() {
    updateDrawerMode();
    const searching = state.search.trim() !== '';
    if (document.activeElement !== els.searchInput && els.searchInput.value !== state.search) {
      els.searchInput.value = state.search;
    }
    els.searchClear.classList.toggle('hidden', els.searchInput.value === '' && state.search === '');

    const list = state.filteredConversations;
    const sig = JSON.stringify([
      state.selectedID, state.activeConversationID, searching, state.searchSnippets,
      list.map((c) => [c.id, c.title, c.isPinned, c.updatedAt]),
    ]);
    if (sig === prev.sidebarSig) return;
    prev.sidebarSig = sig;
    if (list.length === 0) {
      els.convList.innerHTML = `<div class="conv-empty">${searching ? '没有找到匹配的手记' : '还没有这篇手记'}</div>`;
      return;
    }
    els.convList.innerHTML = list.map((conversation) => {
      const snippet = searching ? state.searchSnippets[conversation.id] : null;
      return `<button class="conv-item ${conversation.id === state.selectedID ? 'selected' : ''}" data-conv-id="${esc(conversation.id)}">
        <div class="conv-title-row">
          ${state.activeConversationID === conversation.id ? '<span class="conv-dot"></span>' : ''}
          ${conversation.isPinned ? `<span class="conv-pin">${icon('pin-fill', 8)}</span>` : ''}
          <span class="conv-title">${esc(conversation.title)}</span>
        </div>
        ${snippet ? `<div class="conv-snippet">${esc(snippet)}</div>` : ''}
        <div class="conv-date">${formatDay(conversation.updatedAt)}</div>
      </button>`;
    }).join('');
  }

  els.convList.addEventListener('click', (event) => {
    const item = event.target.closest('[data-conv-id]');
    if (!item) return;
    removeContextMenu();
    const drawer = els.app.classList.contains('drawer-mode');
    invoke('ui:selectConversation', { id: item.dataset.convId }).then(() => {
      if (drawer) invoke('ui:setSidebarVisible', { visible: false });
    });
  });

  els.convList.addEventListener('contextmenu', (event) => {
    const item = event.target.closest('[data-conv-id]');
    if (!item) return;
    event.preventDefault();
    const conversation = state.conversations.find((entry) => entry.id === item.dataset.convId);
    if (!conversation) return;
    showContextMenu(event.clientX, event.clientY, conversation);
  });

  els.searchInput.addEventListener('input', () => {
    els.searchClear.classList.toggle('hidden', els.searchInput.value === '');
    invoke('ui:setSearch', { value: els.searchInput.value });
  });
  els.searchInput.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && els.searchInput.value) {
      event.stopPropagation();
      els.searchInput.value = '';
      els.searchClear.classList.add('hidden');
      invoke('ui:setSearch', { value: '' });
    }
  });
  els.searchClear.addEventListener('click', () => {
    els.searchInput.value = '';
    els.searchClear.classList.add('hidden');
    invoke('ui:setSearch', { value: '' });
    els.searchInput.focus();
  });
  els.drawerBackdrop.addEventListener('click', () => invoke('ui:setSidebarVisible', { visible: false }));
  els.btnNewSide.addEventListener('click', () => invoke('ui:newConversation'));
  els.btnNew.addEventListener('click', () => invoke('ui:newConversation'));
  els.btnPin.addEventListener('click', () => invoke('ui:togglePin'));
  els.btnSidebar.addEventListener('click', () => invoke('ui:toggleSidebar'));
  els.btnSettings.addEventListener('click', () => invoke('ui:openSettings'));
  els.btnHide.addEventListener('click', () => invoke('ui:hide'));

  // ---------- 右键菜单 ----------
  function removeContextMenu() {
    if (contextMenuEl) {
      contextMenuEl.remove();
      contextMenuEl = null;
    }
  }

  function showContextMenu(x, y, conversation) {
    removeContextMenu();
    const el = document.createElement('div');
    el.className = 'context-menu';
    const items = [
      { label: conversation.isPinned ? '取消置顶' : '置顶对话', run: () => invoke('ui:togglePinConversation', { id: conversation.id }) },
      { label: '重命名', run: () => openRenameModal(conversation) },
      { sep: true },
      { label: '导出为 Markdown…', run: () => invoke('ui:exportMarkdownFile', { conversationID: conversation.id }) },
      { label: '复制为 Markdown', run: () => invoke('ui:copyMarkdown', { conversationID: conversation.id }) },
      { sep: true },
      { label: '删除对话', danger: true, disabled: state.activeConversationID === conversation.id, run: () => openDeleteConversationModal(conversation) },
    ];
    for (const entry of items) {
      if (entry.sep) {
        const sep = document.createElement('div');
        sep.className = 'ctx-sep';
        el.appendChild(sep);
        continue;
      }
      const button = document.createElement('button');
      button.className = `ctx-item${entry.danger ? ' danger' : ''}`;
      button.textContent = entry.label;
      button.disabled = Boolean(entry.disabled);
      button.addEventListener('click', () => {
        removeContextMenu();
        entry.run();
      });
      el.appendChild(button);
    }
    document.body.appendChild(el);
    const rect = el.getBoundingClientRect();
    const left = Math.min(x, window.innerWidth - rect.width - 22);
    const top = Math.min(y, window.innerHeight - rect.height - 22);
    el.style.left = `${Math.max(20, left)}px`;
    el.style.top = `${Math.max(20, top)}px`;
    contextMenuEl = el;
  }

  // ================= 内容区 =================
  function renderContent() {
    const busy = state.isLoading || state.isSwitchingConversation;
    els.loading.classList.toggle('hidden', !busy);
    els.welcome.classList.toggle('hidden', busy || state.messages.length > 0);
    els.transcript.classList.toggle('hidden', busy || state.messages.length === 0);
    if (busy) return;
    if (state.messages.length === 0) renderWelcome();
    else renderMessages();
  }

  function renderWelcome() {
    const prompts = state.welcomePrompts;
    const needConfig = state.providers.length === 0 || !state.selectedModel;
    const sig = JSON.stringify([prompts, needConfig]);
    if (sig === prev.welcomeSig) return;
    prev.welcomeSig = sig;
    els.welcomeInner.innerHTML = `
      <div class="eyebrow">A LITTLE SPACE FOR BIG IDEAS</div>
      <h1 class="hero">让想法，<br>有个落脚的地方。</h1>
      <p class="lede">整理思绪，解开难题，或者只是聊聊。<br>我在这里，陪你把下一步想清楚。</p>
      <div class="cards">
        ${prompts.map((item) => `<button class="suggestion" data-prompt-id="${esc(item.id)}">
          <span class="sug-icon">${icon(item.symbol, 14)}</span>
          <span class="sug-body">
            <span class="sug-top"><span class="sug-title">${esc(item.title)}</span><span class="sug-cmd">/${esc(item.slashCommand)}</span></span>
            ${item.subtitle ? `<span class="sug-sub">${esc(item.subtitle)}</span>` : ''}
          </span>
          <span class="sug-arrow">${icon('arrow-up-left', 10)}</span>
        </button>`).join('')}
      </div>
      <div class="welcome-links">
        <button class="welcome-link" data-welcome-action="prompts">自定义快捷指令 →</button>
        ${needConfig ? '<button class="welcome-link accent" data-welcome-action="providers">先配置你的模型 →</button>' : ''}
      </div>`;
  }

  els.welcomeInner.addEventListener('click', (event) => {
    const suggestion = event.target.closest('[data-prompt-id]');
    if (suggestion) {
      const prompt = state.welcomePrompts.find((item) => item.id === suggestion.dataset.promptId);
      if (prompt) applyPromptTemplate(prompt.template);
      return;
    }
    const link = event.target.closest('[data-welcome-action]');
    if (link) {
      invoke('ui:openSettings', { tab: link.dataset.welcomeAction === 'prompts' ? 'prompts' : 'providers' });
    }
  });

  function applyPromptTemplate(template) {
    dismissedSlashDraft = null;
    slashMatches = [];
    renderSlashMenu();
    els.editor.value = template;
    autoGrow();
    invoke('ui:setDraft', { value: template });
    focusEditorAtEnd();
  }

  // ---------- 消息渲染 ----------
  const webtoolsOverride = new Map();

  /** 只允许 http/https 外链，避免把来源里的 javascript: 之类链接渲染成可点击。 */
  function safeExternalURL(url) {
    try {
      const parsed = new URL(String(url || ''));
      return ['https:', 'http:'].includes(parsed.protocol.toLowerCase()) ? parsed.toString() : '';
    } catch {
      return '';
    }
  }

  function reasoningOpen(message) {
    if (reasoningOverride.has(message.id)) return reasoningOverride.get(message.id);
    return message.status === 'generating' && !message.content;
  }

  function webtoolsOpen(message) {
    if (webtoolsOverride.has(message.id)) return webtoolsOverride.get(message.id);
    return message.status === 'generating';
  }

  function messageSignature(message, isLast) {
    return JSON.stringify([
      message.role, message.content, message.reasoning, message.status, message.error,
      message.finishReason, message.totalTokens, message.actualModel, message.attachments,
      message.serverToolCalls, message.annotations,
      isLast, state.isGenerating, state.isCurrentGenerating, reasoningOpen(message), webtoolsOpen(message),
    ]);
  }

  function renderMessageHTML(message, isLast) {
    if (message.role === 'divider') {
      return `<div class="divider-row">
        <span class="line"></span><span class="label">已开启新上下文</span>
        ${!state.isCurrentGenerating ? `<button class="remove" data-action="remove-divider" data-msg-id="${esc(message.id)}">移除</button>` : ''}
        <span class="line"></span>
      </div>`;
    }
    if (message.role === 'user') {
      const thumbs = (message.attachments || []).map((att) => `<button class="thumb-wrap" data-preview="${esc(att.id)}" data-file="${esc(att.filename)}" data-w="${att.width}" data-h="${att.height}" title="查看图片">
          <span class="ph">${icon('image', 18)}</span><img data-file="${esc(att.filename)}" alt="" />
        </button>`).join('');
      return `<div class="msg-head"><span class="msg-name">你</span></div>
        <div class="bubble">
          ${thumbs ? `<div class="user-thumbs">${thumbs}</div>` : ''}
          ${message.content ? `<div class="user-text">${esc(message.content)}</div>` : ''}
        </div>
        <div class="actions">
          <button class="act-btn" data-action="copy-text" data-idle="复制" data-msg-id="${esc(message.id)}" ${message.content ? '' : 'disabled'}>复制</button>
          ${!state.isGenerating ? `<button class="act-btn" data-action="edit-msg" data-msg-id="${esc(message.id)}">编辑重发</button>
          <button class="act-btn" data-action="delete-turn" data-turn-id="${esc(message.turnID)}">删除本轮</button>` : ''}
          <span class="action-spacer"></span>
        </div>`;
    }
    // assistant
    const open = reasoningOpen(message);
    let html = `<div class="msg-head">${mark(18, 'var(--accent)')}<span class="msg-name">CornerTalk</span><span class="msg-model" title="${esc(message.actualModel)}">${esc(message.actualModel)}</span></div>`;
    const toolCalls = Array.isArray(message.serverToolCalls) ? message.serverToolCalls : [];
    const toolSummary = toolCalls.length || (message.annotations || []).length
      ? api.summarizeWebTools(toolCalls, message.annotations || [])
      : null;
    if (toolSummary && (toolSummary.items.length || toolSummary.sources.length)) {
      const toolsOpen = webtoolsOpen(message);
      const label = toolSummary.text
        || (message.status === 'generating' ? '正在联网检索…' : '联网工具调用');
      html += `<div class="webtools">
        <div class="webtools-head">
          <button class="webtools-toggle" data-action="toggle-webtools" data-msg-id="${esc(message.id)}">
            <span class="chev">${icon(toolsOpen ? 'chevron-down' : 'chevron-right', 8)}</span>${icon('globe', 11)}
            <span>${esc(label)}</span>
          </button>
        </div>
        ${toolsOpen && toolSummary.items.length ? `<div class="webtools-body">${toolSummary.items.map((item) => `<div class="webtools-step${item.status === 'failed' ? ' failed' : ''}">${esc(item.text)}</div>`).join('')}</div>` : ''}
      </div>`;
    }
    if (message.reasoning) {
      html += `<div class="reasoning">
        <div class="reasoning-head">
          <button class="reasoning-toggle" data-action="toggle-reasoning" data-msg-id="${esc(message.id)}">
            <span class="chev">${icon(open ? 'chevron-down' : 'chevron-right', 8)}</span>${icon('brain', 11)}
            <span>${message.status === 'generating' && !message.content ? '正在深度思考…' : '深度思考过程'}</span>
          </button>
          ${open ? `<button class="reasoning-copy act-btn" data-action="copy-reasoning" data-idle="复制思考" data-msg-id="${esc(message.id)}">复制思考</button>` : ''}
        </div>
        ${open ? `<div class="reasoning-body">${esc(message.reasoning)}</div>` : ''}
      </div>`;
    }
    if (!message.content && !message.reasoning && message.status === 'generating') {
      html += `<div class="thinking-row"><span class="spinner mini"></span><span>正在想一想…</span></div>`;
    } else if (message.content) {
      html += `<div class="md">${api.renderMarkdown(message.content)}</div>`;
    }
    if (toolSummary && toolSummary.sources.length) {
      html += `<div class="sources">
        <div class="sources-title">参考来源</div>
        ${toolSummary.sources.slice(0, 12).map((source, index) => {
    const href = safeExternalURL(source.url);
    if (!href) return '';
    return `<a class="source-item" href="${esc(href)}" title="${esc(href)}"><span class="source-index">${index + 1}</span><span class="source-name">${esc(source.title)}</span>${source.siteName ? `<span class="source-site">${esc(source.siteName)}</span>` : ''}</a>`;
  }).join('')}
      </div>`;
    }
    if (message.status === 'generating') {
      html += `<div class="actions"><span class="act-status ink">${!message.content && message.reasoning ? '正在深度思考…' : '正在回答…'}</span></div>`;
    } else {
      html += `<div class="actions">
        <button class="act-btn" data-action="copy-text" data-idle="复制回答" data-msg-id="${esc(message.id)}" ${message.content ? '' : 'disabled'}>复制回答</button>
        ${isLast ? `<button class="act-btn" data-action="retry-msg" data-msg-id="${esc(message.id)}" ${state.isGenerating ? 'disabled' : ''}>${message.status === 'complete' ? '重新生成' : '重试'}</button>` : ''}
        ${!state.isGenerating ? `<button class="act-btn secondary" data-action="delete-turn" data-turn-id="${esc(message.turnID)}">删除</button>` : ''}
        ${message.status !== 'complete'
    ? `<span class="act-status">${esc(STATUS_TITLES[message.status] || message.status)}</span>`
    : `<span class="act-status faint">${message.totalTokens != null ? `${esc(message.totalTokens)} tokens` : '用量未知'}</span>`}
      </div>`;
    }
    if (message.error) html += `<div class="error-text">${esc(message.error)}</div>`;
    if (message.finishReason === 'length') html += `<div class="truncate-note">已达到服务商输出上限，回答被截断。</div>`;
    return html;
  }

  function hydrateImages(root) {
    root.querySelectorAll('img[data-file]').forEach((img) => {
      if (img.dataset.loaded) return;
      img.dataset.loaded = '1';
      getImage(img.dataset.file).then((url) => {
        if (url) img.src = url;
        else img.remove();
      });
    });
  }

  let forceMessages = false;

  function renderMessages() {
    const children = Array.from(els.messages.children);
    const existing = new Map(children.map((el) => [el.dataset.msgId, el]));
    const nextIds = new Set();
    state.messages.forEach((message, index) => {
      nextIds.add(message.id);
      let el = existing.get(message.id);
      if (!el) {
        el = document.createElement('div');
        el.dataset.msgId = message.id;
        els.messages.appendChild(el);
      }
      const isLast = index === state.messages.length - 1;
      const sig = messageSignature(message, isLast);
      if (el._sig !== sig || forceMessages) {
        el.className = message.role === 'divider' ? '' : `msg msg-${message.role}`;
        el.innerHTML = renderMessageHTML(message, isLast);
        el._sig = sig;
        hydrateImages(el);
      }
    });
    for (const [id, el] of existing) {
      if (!nextIds.has(id)) {
        el.remove();
        reasoningOverride.delete(id);
        webtoolsOverride.delete(id);
      }
    }
    forceMessages = false;
  }

  function renderMessagesForce() {
    forceMessages = true;
    if (state && state.messages.length > 0) renderMessages();
  }

  function handleScroll(prevCount, prevSelected, prevLen, lastLen) {
    if (state.messages.length === 0) {
      stickToBottom = true;
      return;
    }
    const forced = prevCount !== state.messages.length || prevSelected !== state.selectedID;
    if (forced) {
      stickToBottom = true;
      scrollToBottom();
    } else if (lastLen !== prevLen && stickToBottom) {
      scrollToBottom();
    }
  }

  function scrollToBottom() {
    els.transcript.scrollTop = els.transcript.scrollHeight;
  }

  els.transcript.addEventListener('scroll', () => {
    stickToBottom = els.transcript.scrollHeight - els.transcript.scrollTop - els.transcript.clientHeight < 24;
  });

  // ---------- 消息区点击 ----------
  els.messages.addEventListener('click', (event) => {
    const copyCode = event.target.closest('.copy-code');
    if (copyCode) {
      const code = copyCode.closest('.codeblock')?.querySelector('code');
      if (!code) return;
      window.CT.copyText(code.textContent).then((ok) => {
        if (!ok) return;
        copyCode.textContent = '已复制';
        setTimeout(() => { if (copyCode.isConnected) copyCode.textContent = '复制代码'; }, 1500);
      });
      return;
    }
    const link = event.target.closest('.md a');
    if (link) {
      event.preventDefault();
      invoke('ui:openExternal', { url: link.getAttribute('href') });
      return;
    }
    const sourceLink = event.target.closest('.sources a');
    if (sourceLink) {
      event.preventDefault();
      invoke('ui:openExternal', { url: sourceLink.getAttribute('href') });
      return;
    }
    const preview = event.target.closest('[data-preview]');
    if (preview) {
      openPreviewModal(preview.dataset.file, preview.dataset.w, preview.dataset.h);
      return;
    }
    const button = event.target.closest('[data-action]');
    if (button && !button.disabled) handleMessageAction(button);
  });

  function flashLabel(button, idleLabel) {
    button.textContent = '已复制';
    button.classList.add('copied');
    if (button._timer) clearTimeout(button._timer);
    button._timer = setTimeout(() => {
      if (!button.isConnected) return;
      button.textContent = idleLabel;
      button.classList.remove('copied');
    }, 1500);
  }

  function handleMessageAction(button) {
    const action = button.dataset.action;
    const message = state.messages.find((item) => item.id === button.dataset.msgId);
    if (action === 'copy-text' && message) {
      window.CT.copyText(message.content || '').then((ok) => { if (ok) flashLabel(button, button.dataset.idle || '复制'); });
    } else if (action === 'copy-reasoning' && message) {
      window.CT.copyText(message.reasoning || '').then((ok) => { if (ok) flashLabel(button, '复制思考'); });
    } else if (action === 'toggle-reasoning' && message) {
      reasoningOverride.set(message.id, !reasoningOpen(message));
      const el = els.messages.querySelector(`[data-msg-id="${CSS.escape(message.id)}"]`);
      if (el) el._sig = null;
      renderMessages();
    } else if (action === 'toggle-webtools' && message) {
      webtoolsOverride.set(message.id, !webtoolsOpen(message));
      const el = els.messages.querySelector(`[data-msg-id="${CSS.escape(message.id)}"]`);
      if (el) el._sig = null;
      renderMessages();
    } else if (action === 'retry-msg' && message) {
      stickToBottom = true;
      invoke('ui:retry', { messageID: message.id });
    } else if (action === 'delete-turn') {
      invoke('ui:deleteTurn', { turnID: button.dataset.turnId });
    } else if (action === 'remove-divider') {
      invoke('ui:deleteMessage', { id: button.dataset.msgId });
    } else if (action === 'edit-msg' && message) {
      openEditModal(message);
    }
  }

  // ================= 弹窗 =================
  function openModal(innerHTML, options = {}) {
    // 若旧弹窗带有清理回调（例如等待用户确认发送），被新弹窗替换时先按取消处理，避免主进程一直等待。
    if (modalCleanup) {
      const previous = modalCleanup;
      modalCleanup = null;
      try { previous('replaced'); } catch { /* 忽略 */ }
    }
    els.modalLayer.innerHTML = `<div class="backdrop">${innerHTML}</div>`;
    modalCleanup = typeof options.onClose === 'function' ? options.onClose : null;
    // 弹窗期间禁止「点外部自动收起」：窗口一收，弹窗跟着消失，主进程的询问就永远等不到答复。
    notifyModal(true);
    const backdrop = els.modalLayer.querySelector('.backdrop');
    backdrop.addEventListener('pointerdown', (event) => {
      if (event.target === backdrop && backdrop.dataset.dismissable === '1') closeModal();
    });
    els.modalLayer.querySelectorAll('[data-modal-close]').forEach((button) => {
      button.addEventListener('click', closeModal);
    });
  }

  function closeModal() {
    const cleanup = modalCleanup;
    modalCleanup = null;
    els.modalLayer.innerHTML = '';
    notifyModal(false);
    if (cleanup) {
      try { cleanup(); } catch { /* 忽略 */ }
    }
  }

  function openPreviewModal(file, width, height) {
    openModal(`<div class="sheet" style="width:min(720px, calc(100% - 40px))">
      <div class="sheet-head">
        <span class="sheet-dim">${esc(width)} × ${esc(height)}</span>
        <button class="ghost-btn" data-modal-close style="height:28px">关闭</button>
      </div>
      <div class="preview-img-wrap" id="previewWrap"><span class="spinner"></span></div>
    </div>`);
    const backdrop = els.modalLayer.querySelector('.backdrop');
    backdrop.dataset.dismissable = '1';
    getImage(file).then((url) => {
      const wrap = $('previewWrap');
      if (!wrap) return;
      wrap.innerHTML = url ? `<img src="${url}" alt="" />` : '<span class="sheet-text">无法加载图片文件</span>';
    });
  }

  function openEditModal(message) {
    const hasFollowing = state.messages[state.messages.length - 1]?.turnID !== message.turnID;
    openModal(`<div class="sheet">
      <h3 class="sheet-title">编辑消息并重发</h3>
      <textarea class="field edit-area" id="editArea" spellcheck="false">${esc(message.content)}</textarea>
      ${hasFollowing ? '<p class="sheet-note">重新发送将删除此轮之后的后续对话，并基于修改后的内容重新生成回答。</p>' : ''}
      <div class="sheet-actions">
        <button class="plain-btn" data-modal-close>取消</button>
        <span class="spacer"></span>
        <button class="primary-btn" id="editSave">保存并重发</button>
      </div>
    </div>`);
    const area = $('editArea');
    const saveButton = $('editSave');
    const refresh = () => { saveButton.disabled = !area.value.trim() && !(message.attachments || []).length; };
    const save = () => {
      const text = area.value;
      if (!text.trim() && !(message.attachments || []).length) return;
      closeModal();
      invoke('ui:editAndResend', { messageID: message.id, content: text });
    };
    area.addEventListener('input', refresh);
    area.addEventListener('keydown', (event) => {
      if (event.key === 'Enter' && (event.ctrlKey || event.metaKey)) {
        event.preventDefault();
        save();
      }
    });
    saveButton.addEventListener('click', save);
    refresh();
    area.focus();
    try { area.setSelectionRange(area.value.length, area.value.length); } catch { /* 忽略 */ }
  }

  function openRenameModal(conversation) {
    openModal(`<div class="sheet">
      <h3 class="sheet-title">重命名对话</h3>
      <input class="field" id="renameInput" type="text" maxlength="100" placeholder="标题" value="${esc(conversation.title)}" />
      <div class="sheet-actions">
        <button class="plain-btn" data-modal-close>取消</button>
        <span class="spacer"></span>
        <button class="primary-btn" id="renameSave">保存</button>
      </div>
    </div>`);
    const input = $('renameInput');
    const save = () => {
      const title = input.value.trim();
      if (!title) return;
      closeModal();
      invoke('ui:renameConversation', { id: conversation.id, title });
    };
    $('renameSave').addEventListener('click', save);
    input.addEventListener('keydown', (event) => { if (event.key === 'Enter') save(); });
    input.focus();
    input.select();
  }

  function openDeleteConversationModal(conversation) {
    openModal(`<div class="sheet">
      <h3 class="sheet-title">删除这段对话？</h3>
      <p class="sheet-text">对话、消息及其附带图片将永久从本机删除。</p>
      <div class="sheet-actions">
        <button class="plain-btn" data-modal-close>取消</button>
        <span class="spacer"></span>
        <button class="ghost-btn danger" id="deleteConfirm">删除</button>
      </div>
    </div>`);
    $('deleteConfirm').addEventListener('click', () => {
      closeModal();
      invoke('ui:deleteConversation', { id: conversation.id });
    });
  }

  // 主进程询问：公网服务商首次发送 / 地址变化后的费用与隐私确认
  api.onAsk((question) => {
    if (!question || question.kind !== 'providerConsent' || !question.provider) {
      if (question) api.answerAsk(question.id, false);
      return;
    }
    const provider = question.provider;
    let answered = false;
    const respond = (value) => {
      if (answered) return;
      answered = true;
      api.answerAsk(question.id, value);
    };
    // Esc、点关闭、被其他弹窗替换等任何非“同意”的关闭方式都按拒绝回复主进程，避免发送流程卡住。
    openModal(`<div class="sheet">
      <h3 class="sheet-title">将对话发送给${esc(provider.name)}？</h3>
      <p class="sheet-text">服务地址：${esc(provider.baseURL)}\n\n本次输入和最近的完整对话将发送给该服务商。API 按账号额度计费，与网页版会员独立。聊天记录保存在本机，未加密。</p>
      ${provider.insecure ? '<p class="sheet-text warn">该地址是远程明文 HTTP：API Key 与对话内容将以明文传输，可能被同一网络中的其他人截获。</p>' : ''}
      <div class="sheet-actions">
        <button class="plain-btn" id="consentCancel">取消</button>
        <span class="spacer"></span>
        <button class="primary-btn" id="consentOk">同意并发送</button>
      </div>
    </div>`, { onClose: () => respond(false) });
    $('consentCancel').addEventListener('click', () => closeModal());
    $('consentOk').addEventListener('click', () => {
      answered = true;
      closeModal();
      api.answerAsk(question.id, true);
    });
  });

  // ================= 提示条 =================
  function renderNotice() {
    const notice = state.notice || '';
    const action = state.noticeAction || null;
    const sig = JSON.stringify([notice, action]);
    if (sig === prev.notice) return;
    prev.notice = sig;
    if (!notice) {
      els.noticeBar.classList.add('hidden');
      els.noticeBar.innerHTML = '';
      return;
    }
    els.noticeBar.classList.remove('hidden');
    els.noticeBar.innerHTML = `${icon('info', 13)}<div class="notice-text">${esc(notice)}</div>`
      + (action ? `<button class="notice-action" id="noticeAction">${esc(action.label || '打开设置')}</button>` : '')
      + `<button class="notice-close" title="关闭提示">${icon('xmark', 11)}</button>`;
    const actionButton = els.noticeBar.querySelector('.notice-action');
    if (actionButton) {
      actionButton.addEventListener('click', () => {
        // 动作既可以是「打开设置某页」，也可以是一条修复命令（例如一键启用被停用的服务商）。
        if (action.command) invoke(action.command, action.payload || {});
        else invoke('ui:openSettings', { tab: action.tab || 'providers' });
        invoke('ui:clearNotice');
      });
    }
    els.noticeBar.querySelector('.notice-close').addEventListener('click', () => invoke('ui:clearNotice'));
  }

  // ================= 输入区 =================
  function autoGrow() {
    const editor = els.editor;
    editor.style.height = 'auto';
    const height = Math.min(160, Math.max(44, editor.scrollHeight + 2));
    editor.style.height = `${height}px`;
    editor.style.overflowY = editor.scrollHeight > 160 ? 'auto' : 'hidden';
  }

  function focusEditorAtEnd() {
    els.editor.focus({ preventScroll: true });
    const length = els.editor.value.length;
    try { els.editor.setSelectionRange(length, length); } catch { /* 忽略 */ }
  }

  function canSend() {
    return Boolean(state) && !state.isGenerating && !state.isLoading && !state.isSwitchingConversation
      && (els.editor.value.trim() !== '' || state.draftAttachments.length > 0);
  }

  function submit() {
    if (els.editor.value.trim() === '' && state.draftAttachments.length === 0) return;
    if (!canSend()) return;
    stickToBottom = true;
    invoke('ui:send');
  }

  function computeSlashMatches() {
    const value = els.editor.value;
    if (!value.startsWith('/') || value.includes('\n') || dismissedSlashDraft === value) return [];
    const query = value.slice(1).trim().toLowerCase();
    if (!query) return state.prompts;
    return state.prompts.filter((item) => item.slashCommand.toLowerCase().includes(query)
      || item.title.toLowerCase().includes(query));
  }

  function renderSlashMenu() {
    if (!slashMatches.length) {
      els.slashMenu.classList.add('hidden');
      els.slashMenu.innerHTML = '';
      return;
    }
    els.slashMenu.classList.remove('hidden');
    const limit = Math.min(6, slashMatches.length);
    els.slashMenu.innerHTML = slashMatches.slice(0, limit).map((item, index) => `<button class="slash-item ${index === slashSelection ? 'active' : ''}" data-slash-index="${index}">
      <span class="slash-ic">${icon(item.symbol, 11)}</span>
      <span class="slash-cmd">/${esc(item.slashCommand)}</span>
      <span class="slash-title">${esc(item.title)}</span>
      ${item.subtitle ? `<span class="slash-sub">${esc(item.subtitle)}</span>` : ''}
    </button>`).join('');
  }

  function updateSlashMenu(resetSelection) {
    if (!state) return;
    const next = computeSlashMatches();
    slashMatches = next;
    if (resetSelection) slashSelection = 0;
    const limit = Math.min(6, slashMatches.length);
    if (slashSelection > limit - 1) slashSelection = Math.max(0, limit - 1);
    renderSlashMenu();
  }

  function applySlashIndex(index) {
    const limit = Math.min(6, slashMatches.length);
    if (!limit) return;
    const item = slashMatches[Math.min(Math.max(0, index), limit - 1)];
    if (item) applyPromptTemplate(item.template);
  }

  els.slashMenu.addEventListener('pointerdown', (event) => event.preventDefault());
  els.slashMenu.addEventListener('click', (event) => {
    const item = event.target.closest('[data-slash-index]');
    if (item) applySlashIndex(Number(item.dataset.slashIndex));
  });

  els.editor.addEventListener('input', () => {
    autoGrow();
    dismissedSlashDraft = null;
    updateSlashMenu(true);
    els.composerBox.classList.toggle('has-draft', els.editor.value.length > 0);
    invoke('ui:setDraft', { value: els.editor.value });
  });

  els.editor.addEventListener('keydown', (event) => {
    if (event.isComposing || event.keyCode === 229) return;
    if (event.key === 'Escape') {
      if (els.modalLayer.innerHTML || contextMenuEl) return; // 交给全局处理
      event.preventDefault();
      event.stopPropagation();
      if (slashMatches.length) {
        dismissedSlashDraft = els.editor.value;
        updateSlashMenu(false);
      } else {
        invoke('ui:hide');
      }
      return;
    }
    if (slashMatches.length) {
      if (event.key === 'ArrowUp') {
        event.preventDefault();
        slashSelection = Math.max(0, slashSelection - 1);
        renderSlashMenu();
        return;
      }
      if (event.key === 'ArrowDown') {
        event.preventDefault();
        slashSelection = Math.min(Math.min(6, slashMatches.length) - 1, slashSelection + 1);
        renderSlashMenu();
        return;
      }
      if (event.key === 'Enter' && !event.shiftKey && !event.ctrlKey && !event.altKey) {
        event.preventDefault();
        applySlashIndex(slashSelection);
        return;
      }
      if (event.key === 'Tab') {
        event.preventDefault();
        applySlashIndex(slashSelection);
        return;
      }
    }
    if (event.key === 'Enter' && !event.shiftKey && !event.ctrlKey && !event.altKey) {
      event.preventDefault();
      submit();
    }
  });

  // 粘贴：剪贴板图片或图片文件直接加入附件；文本走默认粘贴
  const IMAGE_PATH = /\.(png|jpe?g|bmp|gif|webp|ico)$/i;
  function addImageFilesFromFileList(fileList) {
    const files = Array.from(fileList || []);
    const room = Math.max(0, MAX_ATTACHMENTS - (state?.draftAttachments.length || 0));
    let used = 0;
    for (const file of files) {
      if (used >= room) break;
      const isImage = (file.type && file.type.startsWith('image/')) || IMAGE_PATH.test(file.name || '');
      if (!isImage) continue;
      const filePath = api.pathForFile(file);
      if (filePath && IMAGE_PATH.test(filePath)) {
        used += 1;
        invoke('ui:addAttachmentPath', { path: filePath });
      } else if (file.type && file.type.startsWith('image/')) {
        used += 1;
        const reader = new FileReader();
        reader.onload = () => invoke('ui:addAttachmentDataURL', { dataURL: String(reader.result) });
        reader.readAsDataURL(file);
      }
    }
  }

  els.editor.addEventListener('paste', (event) => {
    const data = event.clipboardData;
    if (!data) return;
    const files = [];
    if (data.files && data.files.length) files.push(...data.files);
    if (data.items) {
      for (const item of data.items) {
        if (item.kind === 'file') {
          const file = item.getAsFile();
          if (file) files.push(file);
        }
      }
    }
    if (!files.length) return;
    const hasImage = files.some((file) => (file.type && file.type.startsWith('image/')) || IMAGE_PATH.test(file.name || ''));
    if (!hasImage) return;
    event.preventDefault();
    addImageFilesFromFileList(files);
  });

  // 拖放图片
  let dragDepth = 0;
  els.composerBox.addEventListener('dragenter', (event) => {
    event.preventDefault();
    dragDepth += 1;
    els.composerBox.classList.add('drag-over');
  });
  els.composerBox.addEventListener('dragover', (event) => {
    event.preventDefault();
    if (event.dataTransfer) event.dataTransfer.dropEffect = 'copy';
  });
  els.composerBox.addEventListener('dragleave', () => {
    dragDepth = Math.max(0, dragDepth - 1);
    if (dragDepth === 0) els.composerBox.classList.remove('drag-over');
  });
  els.composerBox.addEventListener('drop', (event) => {
    event.preventDefault();
    dragDepth = 0;
    els.composerBox.classList.remove('drag-over');
    if (event.dataTransfer) addImageFilesFromFileList(event.dataTransfer.files);
  });
  window.addEventListener('dragover', (event) => event.preventDefault());
  window.addEventListener('drop', (event) => {
    event.preventDefault();
    if (event.target.closest && event.target.closest('#composerBox')) return;
    if (event.dataTransfer) addImageFilesFromFileList(event.dataTransfer.files);
  });

  els.attachStrip.addEventListener('click', (event) => {
    const remove = event.target.closest('[data-remove-attach]');
    if (remove) {
      invoke('ui:removeDraftAttachment', { id: remove.dataset.removeAttach });
      return;
    }
    const preview = event.target.closest('[data-preview]');
    if (preview) openPreviewModal(preview.dataset.file, preview.dataset.w, preview.dataset.h);
  });

  els.toolbar.addEventListener('click', (event) => {
    const tool = event.target.closest('[data-tool]');
    if (!tool || tool.disabled) return;
    switch (tool.dataset.tool) {
      case 'pick-image': invoke('ui:pickImages'); break;
      case 'paste': invoke('ui:pasteClipboard'); break;
      case 'thinking': invoke('ui:toggleThinking'); break;
      case 'websearch': invoke('ui:toggleWebSearch'); break;
      case 'divider': invoke('ui:insertDivider'); break;
      case 'stop': invoke('ui:stop'); break;
      case 'send': submit(); break;
      default: break;
    }
  });

  function renderComposer() {
    // 同步草稿文本（用户正在输入时不覆盖本地内容，除非被清空或切换会话）
    if (els.editor.value !== state.draft) {
      const focused = document.activeElement === els.editor;
      const selectionChanged = prev.selectedID !== state.selectedID;
      if (!focused || selectionChanged || state.draft === '') {
        els.editor.value = state.draft;
        autoGrow();
      }
    }
    if (els.editor.value !== prev.draft) {
      dismissedSlashDraft = null;
      updateSlashMenu(true);
      prev.draft = els.editor.value;
    }

    // 待发图片条
    const attachments = state.draftAttachments || [];
    const model = state.selectedModel;
    const stripSig = JSON.stringify([attachments, model?.supportsVision === true]);
    if (stripSig !== prev.stripSig) {
      prev.stripSig = stripSig;
      if (attachments.length === 0) {
        els.attachStrip.classList.add('hidden');
        els.attachStrip.innerHTML = '';
      } else {
        els.attachStrip.classList.remove('hidden');
        els.attachStrip.innerHTML = attachments.map((att) => `<div class="attach-item">
            <button class="attach-thumb" data-preview="${esc(att.id)}" data-file="${esc(att.filename)}" data-w="${att.width}" data-h="${att.height}" title="查看图片">
              <span class="ph">${icon('image', 16)}</span><img data-file="${esc(att.filename)}" alt="" />
            </button>
            <button class="attach-remove" data-remove-attach="${esc(att.id)}" title="移除图片">${icon('xmark-circle', 15)}</button>
          </div>`).join('')
          + (model?.supportsVision !== true ? '<div class="attach-warn">当前模型未开启图片输入，发送前请在设置中开启 Vision 或移除图片。</div>' : '');
        hydrateImages(els.attachStrip);
      }
    }

    // 工具栏
    const usage = state.contextUsage;
    let html = '';
    html += `<button class="tool-btn" data-tool="pick-image" title="添加图片（也可直接 Ctrl+V 粘贴或拖入）" aria-label="添加图片" ${state.isCurrentGenerating || attachments.length >= MAX_ATTACHMENTS ? 'disabled' : ''}>${icon('image', 13)}</button>`;
    html += `<button class="tool-btn" data-tool="paste" title="一键带入剪贴板内容" aria-label="一键带入剪贴板内容" ${state.isCurrentGenerating ? 'disabled' : ''}>${icon('clipboard', 13)}</button>`;
    if (model?.supportsThinking) {
      html += `<button class="think-pill ${state.thinkingEnabled ? 'on' : ''}" data-tool="thinking" title="${state.thinkingEnabled ? '深度思考已开启（点击关闭）' : '开启深度思考模式'}" ${state.isCurrentGenerating ? 'disabled' : ''}>${icon('brain', 10)}<span>思考</span></button>`;
    }
    // 联网开关始终显示：不可用时把原因写在提示里，而不是直接藏起来让人以为「没这功能」。
    const webReason = state.webSearchReason || 'ok';
    const webOn = Boolean(state.webSearchEnabled) && Boolean(state.webSearchAvailable);
    const webTitle = state.webSearchAvailable
      ? (state.webSearchEnabled ? '联网搜索已开启（点击关闭）' : '开启联网搜索：模型可自行搜索网页、阅读链接并附来源')
      : (webReason === 'provider'
        ? '当前服务商不是 DeepSeek 官方接口，不支持联网搜索（点击查看说明）'
        : webReason === 'rejected'
          ? '该模型被服务商拒绝过联网工具，已自动关闭（点击查看说明）'
          : '请先选择一个模型');
    html += `<button class="think-pill web ${webOn ? 'on' : ''}${state.webSearchAvailable ? '' : ' off'}" data-tool="websearch" title="${webTitle}" ${state.isCurrentGenerating ? 'disabled' : ''}>${icon('globe', 10)}<span>联网</span></button>`;
    html += `<button class="tool-btn" data-tool="divider" title="开启新上下文（Ctrl+K）" aria-label="开启新上下文" ${state.isCurrentGenerating || state.messages.length === 0 ? 'disabled' : ''}>${icon('scissors', 13)}</button>`;
    html += '<span class="spacer"></span>';
    if (usage.turns > 0 || usage.characters > 400) {
      html += `<span class="usage-text ${usage.exceedsLimit ? 'over' : ''}" title="当前有效上下文：${usage.turns} 轮，约 ${usage.characters} / ${usage.maxCharacters} 字符">${usage.turns}/${usage.maxTurns} 轮 · ${Math.round(usage.ratio * 100)}%</span>`;
    } else {
      html += '<span class="send-hint">↵ 发送 · ⇧↵ 换行</span>';
    }
    if (state.isCurrentGenerating) {
      html += `<button class="stop-btn" data-tool="stop" title="停止回答" aria-label="停止回答">${icon('stop', 12)}</button>`;
    } else {
      const enabled = canSend();
      html += `<button class="send-btn" data-tool="send" title="发送消息" aria-label="发送消息" ${enabled ? '' : 'disabled'}>${icon('arrow-up', 13)}</button>`;
    }
    if (html !== prev.toolbarHTML) {
      prev.toolbarHTML = html;
      els.toolbar.innerHTML = html;
    }
  }

  function renderFooter() {
    let text;
    if (state.isGenerating) text = `${state.isCurrentGenerating ? '当前对话' : '另一段对话'}正在回答 · 收起后仍会继续`;
    else if (state.isPinned) text = '已图钉固定 · 点击外部不会收起';
    else text = '你的桌面一角，随时有回应';
    if (text === prev.footerText) return;
    prev.footerText = text;
    els.footer.innerHTML = `<span class="fdot"></span><span>${esc(text)}</span>`;
  }

  // ================= 焦点与菜单请求 =================
  function handleFocusRequests() {
    if (state.focusRequest !== prev.focusRequest) {
      prev.focusRequest = state.focusRequest;
      if (!els.modalLayer.innerHTML) setTimeout(focusEditorAtEnd, 0);
    }
    if (state.searchFocusRequest !== prev.searchFocusRequest) {
      prev.searchFocusRequest = state.searchFocusRequest;
      setTimeout(() => { els.searchInput.focus(); els.searchInput.select(); }, 0);
    }
    if (state.modelMenuRequest !== prev.modelMenuRequest) {
      prev.modelMenuRequest = state.modelMenuRequest;
      if (!state.isCurrentGenerating) openModelMenu();
    }
  }

  // ================= 导出菜单 =================
  els.btnExport.addEventListener('click', () => {
    if (!els.exportMenu.classList.contains('hidden')) {
      els.exportMenu.classList.add('hidden');
      return;
    }
    const empty = state.messages.length === 0;
    els.exportMenu.innerHTML = `
      <button class="menu-item" data-export="file" ${empty ? 'disabled' : ''}>导出为 Markdown…</button>
      <button class="menu-item" data-export="copy" ${empty ? 'disabled' : ''}>复制整段为 Markdown</button>
      <div class="menu-sep"></div>
      <button class="menu-item" data-export="divider" ${state.isCurrentGenerating || empty ? 'disabled' : ''}>开启新上下文（Ctrl+K）</button>`;
    els.exportMenu.classList.remove('hidden');
  });

  els.exportMenu.addEventListener('click', (event) => {
    const item = event.target.closest('[data-export]');
    if (!item || item.disabled) return;
    els.exportMenu.classList.add('hidden');
    if (item.dataset.export === 'file') invoke('ui:exportMarkdownFile', {});
    else if (item.dataset.export === 'copy') invoke('ui:copyMarkdown', {});
    else if (item.dataset.export === 'divider') invoke('ui:insertDivider');
  });

  // 点击空白关闭浮层
  document.addEventListener('pointerdown', (event) => {
    const target = event.target instanceof Element ? event.target : null;
    // 菜单是按钮的兄弟节点（不是子节点），判断“点击在浮层内”必须把按钮和菜单一起算上
    if (!target || !target.closest('#btnModel, #modelMenu')) els.modelMenu.classList.add('hidden');
    if (!target || !target.closest('#btnExport, #exportMenu')) els.exportMenu.classList.add('hidden');
    if (contextMenuEl && !contextMenuEl.contains(target)) removeContextMenu();
  }, true);

  // ================= 全局快捷键 =================
  window.addEventListener('keydown', (event) => {
    if (event.isComposing || event.keyCode === 229) return;
    const key = (event.key || '').toLowerCase();
    const ctrl = event.ctrlKey || event.metaKey;
    if (event.key === 'Escape') {
      if (els.modalLayer.innerHTML) {
        event.preventDefault();
        closeModal();
        return;
      }
      if (contextMenuEl) {
        event.preventDefault();
        removeContextMenu();
        return;
      }
      if (!els.exportMenu.classList.contains('hidden') || !els.modelMenu.classList.contains('hidden')) {
        event.preventDefault();
        els.exportMenu.classList.add('hidden');
        els.modelMenu.classList.add('hidden');
        return;
      }
      if (document.activeElement !== els.editor) {
        if (slashMatches.length) {
          dismissedSlashDraft = els.editor.value;
          updateSlashMenu(false);
          return;
        }
        invoke('ui:hide');
      }
      return;
    }
    if (!state) return;
    if (els.modalLayer.innerHTML) return; // 弹窗打开时屏蔽全局快捷键
    if (ctrl && event.shiftKey && key === 'p') {
      event.preventDefault();
      invoke('ui:togglePin');
      return;
    }
    if (ctrl && !event.shiftKey && !event.altKey) {
      switch (key) {
        case 'n': event.preventDefault(); invoke('ui:newConversation'); break;
        case '\\': event.preventDefault(); invoke('ui:toggleSidebar'); break;
        case 'f': event.preventDefault(); invoke('ui:focusSearch'); break;
        case 'm': event.preventDefault(); invoke('ui:requestModelMenu'); break;
        case 'k': event.preventDefault(); invoke('ui:insertDivider'); break;
        case ',': event.preventDefault(); invoke('ui:openSettings'); break;
        default: break;
      }
    }
  }, true);

  // ================= 八方向自绘缩放 =================
  document.querySelectorAll('.resize-edge, .resize-corner').forEach((handle) => {
    handle.addEventListener('pointerdown', (event) => {
      if (event.button !== 0) return;
      event.preventDefault();
      const edges = (handle.dataset.edges || '').split(',').filter(Boolean);
      if (!edges.length) return;
      const startX = event.screenX;
      const startY = event.screenY;
      document.body.classList.add('resizing');
      try { handle.setPointerCapture(event.pointerId); } catch { /* 忽略 */ }
      api.chat.resizeStart(edges);
      const onMove = (ev) => api.chat.resizeMove({ x: ev.screenX - startX, y: ev.screenY - startY });
      const onEnd = () => {
        document.body.classList.remove('resizing');
        api.chat.resizeEnd();
        handle.removeEventListener('pointermove', onMove);
        handle.removeEventListener('pointerup', onEnd);
        handle.removeEventListener('pointercancel', onEnd);
      };
      handle.addEventListener('pointermove', onMove);
      handle.addEventListener('pointerup', onEnd);
      handle.addEventListener('pointercancel', onEnd);
    });
  });

  // 面板宽度跨过 500px 时切换侧栏抽屉模式
  if (typeof ResizeObserver === 'function') {
    new ResizeObserver(() => updateDrawerMode()).observe(els.panel);
  }
})();
