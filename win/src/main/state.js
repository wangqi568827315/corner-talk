'use strict';

const path = require('path');
const {
  ChatError, CancelledError, SettingsError, errorText, friendlyError,
} = require('../shared/errors');
const {
  newID, makeConversation, makeMessage, keyReference, charCount,
} = require('../shared/records');
const { activeMessages, inspect, build } = require('../shared/context');
const { ChatClient } = require('../shared/chat-client');
const {
  supportsWebSearch, isToolRejection, applyServerToolEvent, normalizeServerToolCalls,
} = require('../shared/web-tools');
const { MarkdownExporter } = require('../shared/markdown-exporter');
const { THEMES } = require('../shared/themes');

const SHORTCUT_KEYS = ['Space', 'K', 'J', 'Enter'];
const SHORTCUT_MODIFIERS = ['Alt', 'CtrlAlt', 'CtrlShift'];
const NOTICE_PROVIDER_CONSENT = 'providerConsent';
/** 已同意发送的地址记录上限（按最近使用保留），避免长时间运行后无限增长。 */
const APPROVED_ENDPOINT_LIMIT = 64;

/**
 * 主进程状态中枢，对应 macOS 版 app/app_state.swift 的 AppState。
 * 所有业务规则、持久化、网络请求都在这里；渲染进程只负责展示与发命令。
 * 依赖全部通过构造注入，便于在纯 Node 环境做单元测试。
 */
class AppState {
  constructor(deps) {
    this.store = deps.store;
    this.client = deps.client || new ChatClient();
    this.secrets = deps.secrets;
    this.attachments = deps.attachments;
    this.prefs = deps.prefs;
    this.clipboard = deps.clipboard || null;
    this.dialogs = deps.dialogs || null;
    this.askUI = deps.askUI || null;
    this.onState = deps.onState || (() => {});
    // 长时运行的关键：没有任何可见窗口时不必构造全量快照（全部会话 + 全部消息），
    // 只推图标需要的几个字段，避免后台挂着时每 40ms 序列化一遍大对象。
    this.canBroadcast = deps.canBroadcast || null;
    this.onIconState = deps.onIconState || null;
    // 流式生成期间只推「正在生成的那条消息」补丁，避免每 40ms 重发整个会话与消息列表。
    this.onPatch = deps.onPatch || null;
    this.emitSeq = 0;
    this.onOpenSettings = deps.onOpenSettings || null;
    this.onResetIconPosition = deps.onResetIconPosition || null;
    this.onHide = deps.onHide || null;
    this.onShortcutChange = deps.onShortcutChange || null;
    this.onThemeChange = deps.onThemeChange || null;
    this.onLayoutChange = deps.onLayoutChange || null;
    this.version = deps.version || '0.1.1';

    this.conversations = [];
    this.providers = [];
    this.models = [];
    this.prompts = [];
    this.messages = [];
    this.selectedID = null;
    this.draft = '';
    this.draftAttachments = [];
    this.search = '';
    this.searchHits = [];
    this.sidebarVisible = false;
    this.isPinned = false;
    this.isLoading = true;
    this.isSwitchingConversation = false;
    this.activeConversationID = null;
    this._notice = null;
    this.noticeAction = null;
    this.focusRequest = 0;
    this.searchFocusRequest = 0;
    this.modelMenuRequest = 0;
    this.settingsTabRequest = null;

    const savedTheme = this.prefs.get('theme', 'aurora');
    this.theme = THEMES[savedTheme] ? savedTheme : 'aurora';
    const locked = this.prefs.get('iconLocked', true);
    this.iconLocked = typeof locked === 'boolean' ? locked : true;
    const scale = Number(this.prefs.get('textScale', 1));
    this.textScale = Number.isFinite(scale) ? Math.min(1.4, Math.max(1, scale)) : 1;
    const key = this.prefs.get('shortcutKey', 'Space');
    this.shortcutKey = SHORTCUT_KEYS.includes(key) ? key : 'Space';
    const modifiers = this.prefs.get('shortcutModifiers', 'Alt');
    this.shortcutModifiers = SHORTCUT_MODIFIERS.includes(modifiers) ? modifiers : 'Alt';
    this.shortcutError = null;
    this.loginStatus = { openAtLogin: false, supported: false, message: '' };

    this.liveMessage = null;
    this.generation = null;
    this.selectionVersion = 0;
    this.draftAttachmentsByConversation = {};
    this.providerKeyStatus = new Map();
    // 曾被服务商明确拒绝过联网工具的模型（HTTP 400/422），避免每次都白等一次失败请求。
    const rejected = this.prefs.get('webSearchRejectedModels', []);
    this.webSearchRejected = new Set(Array.isArray(rejected) ? rejected.filter((id) => typeof id === 'string') : []);
    this.draftTimer = null;
    this.searchTimer = null;
    this.initialized = false;
  }

  // ---------- 派生状态 ----------

  get selectedConversation() {
    return this.conversations.find((item) => item.id === this.selectedID) || null;
  }

  get selectedModel() {
    const conversation = this.selectedConversation;
    return this.models.find((item) => item.id === conversation?.modelID) || null;
  }

  get enabledModels() {
    return this.models.filter((model) => model.enabled
      && this.providers.some((provider) => provider.id === model.providerID && provider.enabled));
  }

  get welcomePrompts() {
    return this.prompts.filter((item) => item.pinnedToWelcome).slice(0, 4);
  }

  get contextUsage() {
    return inspect(this.messages, this.draft);
  }

  get thinkingEnabled() {
    return Boolean(this.selectedConversation?.thinkingEnabled) && Boolean(this.selectedModel?.supportsThinking);
  }

  /** 当前模型是否允许声明 DeepSeek 服务端联网搜索 / 阅读链接工具。 */
  get webSearchAvailable() {
    const model = this.selectedModel;
    const provider = model ? this.providers.find((item) => item.id === model.providerID) : null;
    if (!model || !provider) return false;
    return supportsWebSearch(provider, model) && !this.webSearchRejected.has(model.id);
  }

  /** 开关不可用的原因，供界面把话说清楚：ok / noModel / provider / rejected。 */
  get webSearchReason() {
    const model = this.selectedModel;
    const provider = model ? this.providers.find((item) => item.id === model.providerID) : null;
    if (!model || !provider) return 'noModel';
    if (!supportsWebSearch(provider, model)) return 'provider';
    if (this.webSearchRejected.has(model.id)) return 'rejected';
    return 'ok';
  }

  /** 会话开关本身的状态（与模型是否支持无关，切换模型后仍然保留）。 */
  get webSearchEnabled() {
    return Boolean(this.selectedConversation?.webSearchEnabled);
  }

  /** 某个模型在请求里是否可以声明联网工具。 */
  canUseWebSearch(provider, model) {
    return supportsWebSearch(provider, model) && !this.webSearchRejected.has(model.id);
  }

  /** 记住「这个模型/账号不支持联网工具」，之后不再声明，界面也会直接说明原因。 */
  markWebSearchRejected(modelID) {
    if (!modelID || this.webSearchRejected.has(modelID)) return;
    this.webSearchRejected.add(modelID);
    this.prefs.set('webSearchRejectedModels', [...this.webSearchRejected]);
  }

  get filteredConversations() {
    const needle = this.search.trim().toLowerCase();
    if (!needle) return this.conversations;
    if (this.searchHits.length === 0) {
      return this.conversations.filter((item) => item.title.toLowerCase().includes(needle));
    }
    const lookup = new Map(this.conversations.map((item) => [item.id, item]));
    return this.searchHits.map((hit) => lookup.get(hit.conversationID)).filter(Boolean);
  }

  get isGenerating() {
    return this.activeConversationID != null;
  }

  get isCurrentGenerating() {
    return this.activeConversationID != null && this.activeConversationID === this.selectedID;
  }

  get notice() {
    return this._notice;
  }

  /** 任何普通提示都会清掉上一次提示条上的操作按钮，避免动作错配。 */
  set notice(value) {
    this._notice = value;
    this.noticeAction = null;
  }

  /** 带操作按钮的提示条，例如「去配置」「管理模型」。 */
  showNotice(message, action = null) {
    this._notice = message;
    this.noticeAction = action;
  }

  searchSnippet(conversationID) {
    const hit = this.searchHits.find((item) => item.conversationID === conversationID);
    return hit ? hit.snippet : null;
  }

  // ---------- 模型可用性 ----------

  /** 刷新「服务商是否已保存密钥」缓存，供模型菜单展示不可用原因（真正的发送仍会实时读取密钥）。 */
  async refreshProviderKeys() {
    const next = new Map();
    for (const provider of this.providers) {
      if (ChatClient.isLocalEndpoint(provider.baseURL)) {
        next.set(provider.id, true);
        continue;
      }
      try {
        // eslint-disable-next-line no-await-in-loop
        const key = await this.secrets.read(keyReference(provider));
        next.set(provider.id, Boolean(key && key.length));
      } catch {
        next.set(provider.id, false);
      }
    }
    this.providerKeyStatus = next;
    return next;
  }

  /**
   * 模型是否可用及不可用原因。密钥状态未知（缓存未刷新）时不做判断，避免误报「未配置密钥」。
   */
  modelAvailability(model) {
    if (!model) return { usable: false, reason: 'modelMissing' };
    if (!model.enabled) return { usable: false, reason: 'modelDisabled' };
    const provider = this.providers.find((item) => item.id === model.providerID);
    if (!provider) return { usable: false, reason: 'providerMissing' };
    if (!provider.enabled) return { usable: false, reason: 'providerDisabled', providerID: provider.id };
    if (this.providerKeyStatus.has(provider.id) && !this.providerKeyStatus.get(provider.id)) {
      return { usable: false, reason: 'missingKey', providerID: provider.id };
    }
    return { usable: true, reason: 'ok' };
  }

  /** 不可用模型对应的提示文案与一键修复动作。 */
  unavailableNotice(model) {
    const provider = model ? this.providers.find((item) => item.id === model.providerID) : null;
    switch (this.modelAvailability(model).reason) {
      case 'modelDisabled':
        return {
          message: `模型「${model.name}」已停用，无法发送。`,
          action: { label: '启用模型', command: 'settings:setModelEnabled', payload: { id: model.id, enabled: true } },
        };
      case 'providerDisabled':
        return {
          message: `服务商「${provider?.name || '未知'}」已停用，模型「${model.name}」暂时不可用。`,
          action: { label: '启用服务商', command: 'settings:setProviderEnabled', payload: { id: provider?.id, enabled: true } },
        };
      case 'providerMissing':
        return {
          message: `模型「${model.name}」所属的服务商已不存在，请在设置中重新选择服务商。`,
          action: { label: '管理模型', tab: 'models' },
        };
      case 'missingKey':
        return {
          message: `请先在设置中保存 ${provider?.name || '该服务商'} 的 API Key。`,
          action: { label: '去配置', tab: 'providers' },
        };
      default:
        return {
          message: '当前没有可用的模型，请先在设置中添加并启用一个模型。',
          action: { label: '管理模型', tab: 'models' },
        };
    }
  }

  /** 启动或配置变化后，如果当前对话的模型不可用，给出明确原因而不是让用户面对「暂无可用模型」。 */
  announceUnavailableModel() {
    if (this.isGenerating || this.notice) return;
    const conversation = this.selectedConversation;
    if (!conversation) return;
    const model = this.models.find((item) => item.id === conversation.modelID);
    if (!model || this.modelAvailability(model).usable) return;
    const { message, action } = this.unavailableNotice(model);
    this.showNotice(message, action);
  }

  viewState() {
    const searchSnippets = {};
    for (const hit of this.searchHits) searchSnippets[hit.conversationID] = hit.snippet;
    return {
      seq: this.emitSeq,
      version: this.version,
      conversations: this.conversations,
      providers: this.providers,
      models: this.models,
      prompts: this.prompts,
      messages: this.messages,
      selectedID: this.selectedID,
      draft: this.draft,
      draftAttachments: this.draftAttachments,
      search: this.search,
      searchHits: this.searchHits,
      searchSnippets,
      sidebarVisible: this.sidebarVisible,
      isPinned: this.isPinned,
      isLoading: this.isLoading,
      isSwitchingConversation: this.isSwitchingConversation,
      activeConversationID: this.activeConversationID,
      notice: this.notice,
      noticeAction: this.noticeAction,
      theme: this.theme,
      iconLocked: this.iconLocked,
      textScale: this.textScale,
      shortcutKey: this.shortcutKey,
      shortcutModifiers: this.shortcutModifiers,
      shortcutError: this.shortcutError,
      focusRequest: this.focusRequest,
      searchFocusRequest: this.searchFocusRequest,
      modelMenuRequest: this.modelMenuRequest,
      settingsTabRequest: this.settingsTabRequest,
      loginStatus: this.loginStatus,
      selectedConversation: this.selectedConversation,
      selectedModel: this.selectedModel,
      enabledModels: this.enabledModels,
      modelAvailability: Object.fromEntries(this.models.map((model) => [model.id, this.modelAvailability(model)])),
      webSearchAvailable: this.webSearchAvailable,
      webSearchReason: this.webSearchReason,
      webSearchEnabled: Boolean(this.selectedConversation?.webSearchEnabled),
      welcomePrompts: this.welcomePrompts,
      contextUsage: this.contextUsage,
      thinkingEnabled: this.thinkingEnabled,
      isGenerating: this.isGenerating,
      isCurrentGenerating: this.isCurrentGenerating,
      filteredConversations: this.filteredConversations,
    };
  }

  emit() {
    try {
      this.emitSeq += 1;
      if (this.canBroadcast && !this.canBroadcast()) {
        // 聊天窗与设置窗都不可见：跳过全量快照，只更新悬浮图标（生成中/主题/锁定）。
        if (this.onIconState) this.onIconState(this.iconState());
        return;
      }
      this.onState(this.viewState());
    } catch {
      // 窗口已销毁时忽略广播失败
    }
  }

  /**
   * 流式增量推送：只带正在生成的那条消息与几个派生字段。
   * 长时间生成、对话很长时，这比每 40ms 重发全量快照省下数量级的 IPC 与重渲染开销。
   */
  emitPatch(message) {
    try {
      this.emitSeq += 1;
      if (this.canBroadcast && !this.canBroadcast()) {
        if (this.onIconState) this.onIconState(this.iconState());
        return;
      }
      if (!this.onPatch) {
        this.onState(this.viewState());
        return;
      }
      this.onPatch({
        seq: this.emitSeq,
        message: { ...message },
        contextUsage: this.contextUsage,
        activeConversationID: this.activeConversationID,
        isGenerating: this.isGenerating,
        isCurrentGenerating: this.isCurrentGenerating,
      });
    } catch {
      // 窗口已销毁时忽略广播失败
    }
  }

  /** 悬浮图标只需要这几个字段，避免为它构造全量快照。 */
  iconState() {
    return {
      theme: this.theme,
      iconLocked: this.iconLocked,
      isGenerating: this.isGenerating,
      isCurrentGenerating: this.isCurrentGenerating,
    };
  }

  // ---------- 启动与重载 ----------

  async load() {
    try {
      this.restoreDraftAttachments();
      this.reload();
      await this.refreshProviderKeys();
      if (this.conversations.length) await this.select(this.conversations[0].id);
      else await this.newConversation();
      await this.refreshReadyModels();
      this.announceUnavailableModel();
    } catch (error) {
      this.notice = `无法打开本地数据：${errorText(error)}`;
    }
    this.isLoading = false;
    this.initialized = true;
    this.emit();
  }

  reload() {
    const snapshot = this.store.snapshot();
    this.conversations = snapshot.conversations;
    this.providers = snapshot.providers;
    this.models = snapshot.models;
    this.prompts = snapshot.prompts;
    if (this.search.trim()) this.scheduleSearch();
  }

  /** 恢复上次退出前尚未发送的草稿图片（按对话分组）。 */
  restoreDraftAttachments() {
    const stored = this.prefs.get('draftAttachments', null);
    if (!stored || typeof stored !== 'object' || Array.isArray(stored)) return;
    const restored = {};
    for (const [conversationID, list] of Object.entries(stored)) {
      if (!Array.isArray(list)) continue;
      const valid = list.filter((item) => item && typeof item.id === 'string' && typeof item.filename === 'string'
        && (typeof this.attachments.exists !== 'function' || this.attachments.exists(item)));
      if (valid.length) restored[conversationID] = valid.slice(0, this.attachments.maxAttachmentsPerMessage || 4);
    }
    this.draftAttachmentsByConversation = restored;
  }

  persistDraftAttachments() {
    const clean = {};
    for (const [conversationID, list] of Object.entries(this.draftAttachmentsByConversation)) {
      if (Array.isArray(list) && list.length) clean[conversationID] = list;
    }
    try {
      this.prefs.set('draftAttachments', clean);
    } catch {
      // 草稿附件偏好写入失败不影响主流程
    }
  }

  scheduleSearch() {
    if (this.searchTimer) clearTimeout(this.searchTimer);
    const query = this.search.trim();
    if (!query) {
      this.searchHits = [];
      return;
    }
    this.searchTimer = setTimeout(() => {
      this.searchTimer = null;
      try {
        const hits = this.store.searchConversations(query);
        if (this.search.trim() !== query) return;
        this.searchHits = hits;
        this.emit();
      } catch (error) {
        this.notice = `搜索失败：${errorText(error)}`;
        this.emit();
      }
    }, 150);
  }

  setSearch(value) {
    this.search = String(value ?? '');
    if (!this.search.trim()) this.searchHits = [];
    this.scheduleSearch();
  }

  // ---------- 会话切换与草稿 ----------

  async select(id) {
    const version = ++this.selectionVersion;
    this.isSwitchingConversation = true;
    try {
      if (this.selectedID) {
        this.draftAttachmentsByConversation[this.selectedID] = this.draftAttachments;
        this.persistDraftAttachments();
      }
      await this.flushDraft();
      if (this.selectionVersion !== version) return;
      this.selectedID = id;
      this.messages = [];
      this.draft = this.conversations.find((item) => item.id === id)?.draft || '';
      this.draftAttachments = this.draftAttachmentsByConversation[id] || [];
      const loaded = this.store.messages(id);
      if (this.selectedID !== id || this.selectionVersion !== version) return;
      this.messages = loaded;
      if (this.liveMessage && this.liveMessage.conversationID === id) this.display({ ...this.liveMessage });
      this.focusRequest += 1;
    } catch (error) {
      this.notice = errorText(error);
    } finally {
      if (this.selectionVersion === version) this.isSwitchingConversation = false;
    }
  }

  async newConversation(modelID = null) {
    const model = this.enabledModels.find((item) => item.id === modelID)
      || this.enabledModels.find((item) => item.isDefault)
      || this.enabledModels[0];
    if (!model) {
      const fallback = this.models.find((item) => item.isDefault) || this.models[0];
      if (fallback) {
        const { message, action } = this.unavailableNotice(fallback);
        this.showNotice(message, action);
      } else {
        this.showNotice('请先添加并启用一个模型。', { label: '管理模型', tab: 'models' });
      }
      return;
    }
    try {
      await this.flushDraft();
      const conversation = makeConversation({ modelID: model.id });
      this.store.saveConversation(conversation);
      this.reload();
      await this.select(conversation.id);
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  setDraft(value) {
    this.draft = value;
    const id = this.selectedID;
    if (!id) return;
    const conversation = this.conversations.find((item) => item.id === id);
    if (conversation) conversation.draft = value;
    if (this.draftTimer) clearTimeout(this.draftTimer);
    this.draftTimer = setTimeout(() => {
      this.draftTimer = null;
      try {
        this.store.saveDraft(value, id);
      } catch (error) {
        this.notice = `草稿保存失败：${errorText(error)}`;
        this.emit();
      }
    }, 250);
  }

  async flushDraft() {
    if (this.draftTimer) {
      clearTimeout(this.draftTimer);
      this.draftTimer = null;
    }
    if (!this.selectedID) return;
    try {
      this.store.saveDraft(this.draft, this.selectedID);
    } catch (error) {
      this.notice = `草稿保存失败：${errorText(error)}`;
    }
  }

  async rename(id, title) {
    const conversation = this.conversations.find((item) => item.id === id);
    if (!conversation) return;
    const trimmed = String(title ?? '').trim();
    if (!trimmed) return;
    try {
      this.store.saveConversation({ ...conversation, title: Array.from(trimmed).slice(0, 100).join('') });
      this.reload();
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  async deleteConversation(id) {
    if (id === this.activeConversationID) return;
    try {
      const pending = this.draftAttachmentsByConversation[id];
      if (pending) {
        this.attachments.remove(pending);
        delete this.draftAttachmentsByConversation[id];
        this.persistDraftAttachments();
      }
      if (this.selectedID === id) {
        if (this.draftTimer) { clearTimeout(this.draftTimer); this.draftTimer = null; }
        this.attachments.remove(this.draftAttachments);
        this.draftAttachments = [];
        this.selectedID = null;
        this.draft = '';
        this.messages = [];
      }
      const removed = this.store.deleteConversation(id);
      this.attachments.remove(removed);
      this.reload();
      if (this.selectedID == null) {
        if (this.conversations.length) await this.select(this.conversations[0].id);
        else await this.newConversation();
      }
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  async togglePinConversation(id) {
    const conversation = this.conversations.find((item) => item.id === id);
    if (!conversation) return;
    try {
      this.store.saveConversation({ ...conversation, isPinned: !conversation.isPinned });
      this.reload();
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  async toggleThinking() {
    if (this.isCurrentGenerating) return;
    const conversation = this.selectedConversation;
    if (!conversation) return;
    try {
      this.store.saveConversation({ ...conversation, thinkingEnabled: !conversation.thinkingEnabled });
      this.reload();
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  async insertContextDivider() {
    if (this.isCurrentGenerating) return;
    const conversation = this.selectedConversation;
    const model = this.selectedModel || this.enabledModels[0];
    if (!conversation || !model) return;
    if (this.messages.length === 0) {
      this.notice = '当前对话还没有消息，无需分隔上下文。';
      return;
    }
    if (this.messages[this.messages.length - 1]?.role === 'divider') return;
    const divider = makeMessage({
      conversationID: conversation.id, turnID: newID(), role: 'divider', content: '', status: 'complete',
      providerID: model.providerID, modelID: model.id, actualModel: model.modelID,
    });
    try {
      this.store.saveMessage(divider);
      this.messages = [...this.messages, divider];
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  async deleteMessage(id) {
    if (this.isCurrentGenerating) return;
    try {
      const removed = this.store.deleteMessage(id);
      this.attachments.remove(removed);
      this.messages = this.messages.filter((item) => item.id !== id);
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  async deleteTurn(turnID) {
    if (this.isCurrentGenerating || !this.selectedID) return;
    try {
      const removed = this.store.deleteTurn(this.selectedID, turnID);
      this.attachments.remove(removed);
      this.messages = this.messages.filter((item) => item.turnID !== turnID);
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  // ---------- 图片附件 ----------

  addAttachmentImage(image) {
    if (this.draftAttachments.length >= this.attachments.maxAttachmentsPerMessage) {
      this.notice = new ChatError('tooManyAttachments').message;
      return;
    }
    try {
      const saved = this.attachments.saveImage(image);
      this.draftAttachments = [...this.draftAttachments, saved];
      if (this.selectedID) {
        this.draftAttachmentsByConversation[this.selectedID] = this.draftAttachments;
        this.persistDraftAttachments();
      }
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  addAttachmentFromPath(filePath) {
    if (this.draftAttachments.length >= this.attachments.maxAttachmentsPerMessage) {
      this.notice = new ChatError('tooManyAttachments').message;
      return;
    }
    try {
      const saved = this.attachments.savePath(filePath);
      this.draftAttachments = [...this.draftAttachments, saved];
      if (this.selectedID) {
        this.draftAttachmentsByConversation[this.selectedID] = this.draftAttachments;
        this.persistDraftAttachments();
      }
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  addAttachmentFromDataURL(dataURL) {
    if (this.draftAttachments.length >= this.attachments.maxAttachmentsPerMessage) {
      this.notice = new ChatError('tooManyAttachments').message;
      return;
    }
    try {
      const saved = this.attachments.saveDataURL(dataURL);
      this.draftAttachments = [...this.draftAttachments, saved];
      if (this.selectedID) {
        this.draftAttachmentsByConversation[this.selectedID] = this.draftAttachments;
        this.persistDraftAttachments();
      }
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  removeDraftAttachment(id) {
    const index = this.draftAttachments.findIndex((item) => item.id === id);
    if (index < 0) return;
    const removed = this.draftAttachments[index];
    this.draftAttachments = this.draftAttachments.filter((item) => item.id !== id);
    this.attachments.remove([removed]);
    if (this.selectedID) {
      this.draftAttachmentsByConversation[this.selectedID] = this.draftAttachments;
      this.persistDraftAttachments();
    }
  }

  /** 一键带入剪贴板：图片加入附件栏，文本按 Markdown 引用块插入草稿。 */
  pasteClipboardIntoDraft() {
    if (!this.clipboard) return;
    const image = this.clipboard.readImage();
    if (image && !image.isEmpty()) {
      this.addAttachmentImage(image);
      if (!this.notice) this.focusRequest += 1;
      return;
    }
    const files = this.clipboard.readFiles() || [];
    const images = files.filter((file) => AttachmentStoreIsImage(file));
    if (images.length > 0) {
      const room = this.attachments.maxAttachmentsPerMessage - this.draftAttachments.length;
      for (const file of images.slice(0, Math.max(0, room))) this.addAttachmentFromPath(file);
      this.focusRequest += 1;
      return;
    }
    const text = (this.clipboard.readText() || '').trim();
    if (text) {
      const quoted = text.split('\n').map((line) => `> ${line}`).join('\n');
      const merged = this.draft.trim() === '' ? `${quoted}\n\n` : `${this.draft}\n\n${quoted}\n\n`;
      this.setDraft(merged);
      this.focusRequest += 1;
      return;
    }
    this.notice = '剪贴板中没有可带入的文字或图片。';
  }

  receiveServiceText(raw) {
    const text = String(raw ?? '').trim();
    if (!text) return;
    const merged = this.draft.trim() === '' ? text : `${this.draft}\n\n${text}`;
    this.setDraft(merged);
    this.focusRequest += 1;
  }

  // ---------- 导出 ----------

  async exportMarkdown(conversationID = null) {
    const id = conversationID || this.selectedID;
    const conversation = this.conversations.find((item) => item.id === id);
    if (!conversation) return null;
    try {
      const list = (id === this.selectedID && this.messages.length) ? this.messages : this.store.messages(id);
      return { title: conversation.title, markdown: MarkdownExporter.export(conversation, list) };
    } catch (error) {
      this.notice = `导出失败：${errorText(error)}`;
      return null;
    }
  }

  async exportMarkdownToFile(conversationID = null) {
    const exported = await this.exportMarkdown(conversationID);
    if (!exported) return;
    const safeName = exported.title.replace(/[\\/:*?"<>|]/g, '-').trim();
    const defaultName = `${safeName || 'CornerTalk对话'}.md`;
    if (!this.dialogs) return;
    try {
      const result = await this.dialogs.saveTextFile(defaultName, exported.markdown);
      if (!result || !result.saved) return;
      this.notice = `已导出 Markdown：${path.basename(result.path)}`;
    } catch (error) {
      this.notice = `写入文件失败：${errorText(error)}`;
    }
    this.emit();
  }

  async copyMarkdown(conversationID = null) {
    const exported = await this.exportMarkdown(conversationID);
    if (!exported || !this.clipboard) return;
    this.clipboard.writeText(exported.markdown);
    this.notice = '已将整段对话复制为 Markdown。';
    this.emit();
  }

  // ---------- 模型切换 ----------

  async switchModel(id, newSession) {
    if (this.isCurrentGenerating) return;
    if (newSession) {
      await this.newConversation(id);
      return;
    }
    const conversation = this.selectedConversation;
    if (!conversation) return;
    try {
      this.store.saveConversation({ ...conversation, modelID: id, draft: this.draft });
      this.reload();
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  // ---------- 服务商 ----------

  providerBusy(id) {
    return this.isGenerating && this.liveMessage?.providerID === id;
  }

  /** 服务商是否可直接使用：已启用，且为本机地址或已保存 API Key。 */
  async providerReady(providerID) {
    const provider = this.providers.find((item) => item.id === providerID);
    if (!provider || !provider.enabled) return false;
    if (ChatClient.isLocalEndpoint(provider.baseURL)) return true;
    try {
      const key = await this.secrets.read(keyReference(provider));
      return Boolean(key && key.length);
    } catch {
      return false;
    }
  }

  /**
   * 默认模型若已停用或所属服务商尚未配置密钥，自动把默认切到第一个可用模型，
   * 避免用户配好自定义服务商后新对话仍落在没配置的 DeepSeek 上。
   */
  async ensureReadyDefault() {
    const isReady = async (item) => Boolean(item) && item.enabled && this.providerReady(item.providerID);
    const current = this.models.find((item) => item.isDefault);
    if (await isReady(current)) return;
    for (const model of this.models) {
      if (model.id === current?.id) continue;
      // eslint-disable-next-line no-await-in-loop
      if (await isReady(model)) {
        this.store.saveModel({ ...model, isDefault: true });
        this.reload();
        return;
      }
    }
  }

  /**
   * 当前空白对话仍挂在已停用或未配密钥的模型上时，自动切到第一个可用模型（优先默认模型）。
   * 否则用户配好自定义服务商后，直接在原来的空白对话里发送仍会提示去配置旧的 DeepSeek。
   */
  async ensureCurrentConversationReady() {
    if (this.isGenerating) return;
    const conversation = this.selectedConversation;
    if (!conversation || this.messages.length > 0) return;
    const current = this.models.find((item) => item.id === conversation.modelID);
    if (current && current.enabled && await this.providerReady(current.providerID)) return;
    const targets = [];
    const preferred = this.enabledModels.find((item) => item.isDefault);
    if (preferred) targets.push(preferred);
    for (const item of this.enabledModels) if (item.id !== preferred?.id) targets.push(item);
    for (const target of targets) {
      // eslint-disable-next-line no-await-in-loop
      if (!(await this.providerReady(target.providerID))) continue;
      this.store.saveConversation({ ...conversation, modelID: target.id });
      this.reload();
      return;
    }
  }

  /** 服务商配置或模型列表变化后，让默认模型与当前空白对话都落到可用模型上。 */
  async refreshReadyModels() {
    await this.ensureReadyDefault();
    await this.ensureCurrentConversationReady();
    // 之前因为「没有可用模型」建不出对话时，配置修好后自动补一个空白对话。
    if (!this.isGenerating && !this.selectedID && this.conversations.length === 0 && this.enabledModels.length > 0) {
      await this.newConversation();
    }
    const model = this.selectedModel;
    if (model && this.modelAvailability(model).usable && this.noticeAction) this.notice = null;
    this.announceUnavailableModel();
  }

  modelBusy(id) {
    return this.isGenerating && this.liveMessage?.modelID === id;
  }

  /**
   * 远程明文 HTTP（自建 / 内网 OpenAI 兼容服务）意味着 API Key 与对话内容以明文传输。
   * 规则：新增或改地址时必须由界面明确告知风险并取得同意（allowInsecure）；
   * 已经按该地址保存过的服务商视为已同意（否则「检测模型 / 测试连接」会被反复拦下）。
   */
  assertSecureEndpoint(provider, allowInsecure = false) {
    const baseURL = ChatClient.normalizeBase(provider?.baseURL);
    if (!ChatClient.isInsecureEndpoint(baseURL)) return;
    if (allowInsecure === true) return;
    const saved = this.providers.find((item) => item.id === provider?.id);
    if (saved && ChatClient.normalizeBase(saved.baseURL) === baseURL) return;
    throw new SettingsError('insecureURL');
  }

  async saveProvider(provider, key, removeKey = false, options = {}) {
    if (this.providerBusy(provider.id)) return;
    const clean = {
      ...provider,
      name: String(provider.name ?? '').trim(),
      baseURL: ChatClient.normalizeBase(provider.baseURL),
    };
    if (!clean.name) throw new SettingsError('emptyProviderName');
    ChatClient.endpoint(clean.baseURL);
    this.assertSecureEndpoint(clean, options.allowInsecure);
    const reference = keyReference(clean);
    if (removeKey) await this.secrets.remove(reference);
    else if (String(key ?? '').trim()) await this.secrets.save(String(key).trim(), reference);
    this.store.saveProvider(clean);
    this.reload();
    await this.refreshProviderKeys();
    await this.refreshReadyModels();
  }

  /** 一键启用 / 停用服务商（聊天页模型菜单的修复动作）。 */
  async setProviderEnabled(id, enabled) {
    const provider = this.providers.find((item) => item.id === id);
    if (!provider) throw new SettingsError('providerNotFound');
    if (this.providerBusy(id)) throw new SettingsError('providerBusy');
    this.store.saveProvider({ ...provider, enabled: Boolean(enabled) });
    this.reload();
    await this.refreshProviderKeys();
    await this.refreshReadyModels();
  }

  /** 一键启用 / 停用模型（聊天页模型菜单的修复动作）。 */
  async setModelEnabled(id, enabled) {
    const model = this.models.find((item) => item.id === id);
    if (!model) throw new SettingsError('modelNotFound');
    if (this.modelBusy(id)) throw new SettingsError('modelBusy');
    const next = { ...model, enabled: Boolean(enabled) };
    if (!next.enabled) next.isDefault = false;
    this.store.saveModel(next);
    this.reload();
    await this.refreshReadyModels();
  }

  /** 会话级联网搜索开关。模型不支持时只说明原因，不改开关，避免「以为开了其实没开」。 */
  async toggleWebSearch() {
    if (this.isCurrentGenerating) return;
    const conversation = this.selectedConversation;
    if (!conversation) return;
    if (!this.webSearchAvailable) {
      const model = this.selectedModel;
      const reason = this.webSearchReason;
      const message = reason === 'provider'
        ? `「${model?.name || '当前模型'}」所属服务商不是 DeepSeek 官方接口，不支持服务端联网搜索；请切换到 DeepSeek 的模型。`
        : reason === 'rejected'
          ? `「${model?.name || '当前模型'}」此前被服务商拒绝过联网工具（HTTP 400/422），已自动关闭；可换用 DeepSeek Flash 再试。`
          : '请先选择一个模型，再开启联网搜索。';
      this.showNotice(message, { label: '管理模型', tab: 'models' });
      return;
    }
    this.store.saveConversation({ ...conversation, webSearchEnabled: !conversation.webSearchEnabled });
    this.reload();
  }

  async providerInUse(id) {
    try {
      return this.store.providerInUse(id);
    } catch {
      return true;
    }
  }

  async deleteProvider(id) {
    if (this.providerBusy(id)) return false;
    const removed = this.store.deleteProvider(id);
    if (removed) {
      try { await this.secrets.remove(`provider.${id}`); } catch { /* 密钥可能不存在 */ }
      this.reload();
      await this.refreshProviderKeys();
    }
    return removed;
  }

  async testConnection(provider, model, pendingKey, options = {}) {
    const clean = { ...provider, baseURL: ChatClient.normalizeBase(provider.baseURL) };
    ChatClient.endpoint(clean.baseURL);
    this.assertSecureEndpoint(clean, options.allowInsecure);
    const trimmed = String(pendingKey ?? '').trim();
    const saved = await this.secrets.read(keyReference(clean));
    const key = trimmed || saved;
    const isLocal = ChatClient.isLocalEndpoint(clean.baseURL);
    if (!isLocal && (!key || !key.length)) throw new SettingsError('missingKey', clean.name);
    return this.client.testConnection(clean, model, key);
  }

  /** 检测服务商可用模型（优先用输入框里尚未保存的 key，其次读已加密保存的 key）。 */
  async listProviderModels(provider, pendingKey, options = {}) {
    const clean = {
      ...provider,
      name: String(provider.name ?? '').trim(),
      baseURL: ChatClient.normalizeBase(provider.baseURL),
    };
    ChatClient.modelsEndpoint(clean.baseURL);
    this.assertSecureEndpoint(clean, options.allowInsecure);
    let key = String(pendingKey ?? '').trim();
    if (!key) {
      try { key = await this.secrets.read(keyReference(clean)); } catch { key = null; }
    }
    const isLocal = ChatClient.isLocalEndpoint(clean.baseURL);
    if (!isLocal && (!key || !key.length)) throw new SettingsError('missingKey', clean.name || '该服务商');
    return this.client.listModels(clean, key);
  }

  async hasProviderKey(provider) {
    try {
      const value = await this.secrets.read(keyReference(provider));
      return Boolean(value);
    } catch (error) {
      throw new Error(errorText(error));
    }
  }

  // ---------- 快捷指令 ----------

  async savePrompt(prompt) {
    const clean = {
      ...prompt,
      title: String(prompt.title ?? '').trim(),
      subtitle: String(prompt.subtitle ?? '').trim(),
    };
    let cmd = String(prompt.slashCommand ?? '').trim();
    if (cmd.startsWith('/')) cmd = cmd.slice(1);
    clean.slashCommand = cmd;
    if (!clean.title || !clean.slashCommand || /\s/.test(clean.slashCommand) || !String(clean.template ?? '').trim()) {
      throw new SettingsError('invalidPrompt');
    }
    if (this.prompts.some((item) => item.id !== clean.id && item.slashCommand.toLowerCase() === clean.slashCommand.toLowerCase())) {
      throw new SettingsError('duplicateCommand', clean.slashCommand);
    }
    this.store.savePrompt(clean);
    this.reload();
  }

  async deletePrompt(id) {
    try {
      this.store.deletePrompt(id);
      this.reload();
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  async resetDefaultPrompts() {
    try {
      this.store.resetDefaultPrompts();
      this.reload();
    } catch (error) {
      this.notice = errorText(error);
    }
  }

  // ---------- 模型配置 ----------

  async saveModel(model) {
    if (this.modelBusy(model.id)) return;
    const name = String(model.name ?? '').trim();
    const modelID = String(model.modelID ?? '').trim();
    if (!name || !modelID) throw new SettingsError('emptyModel');
    if (!this.providers.some((provider) => provider.id === model.providerID)) throw new SettingsError('emptyProviderName');
    const clean = { ...model, name, modelID };
    if (!clean.enabled) clean.isDefault = false;
    this.store.saveModel(clean);
    this.reload();
    if (clean.enabled) await this.refreshReadyModels();
  }

  /** 删除模型：历史对话与消息自动迁移到其他可用模型，默认模型被删时由接替者继任。 */
  async deleteModel(id) {
    const model = this.models.find((item) => item.id === id);
    if (!model) throw new SettingsError('modelNotFound');
    if (this.modelBusy(id)) throw new SettingsError('modelBusy');
    const others = this.models.filter((item) => item.id !== id);
    if (others.length === 0) throw new SettingsError('lastModel');
    const usable = (item) => item.enabled
      && this.providers.some((provider) => provider.id === item.providerID && provider.enabled);
    const candidates = others.filter(usable);
    let fallback = null;
    for (const item of candidates) {
      // eslint-disable-next-line no-await-in-loop
      if (await this.providerReady(item.providerID)) {
        fallback = item;
        break;
      }
    }
    if (!fallback) fallback = candidates[0] || others.find((item) => item.enabled) || others[0];
    const result = this.store.deleteModel(id, fallback.id);
    if (!result || !result.removed) throw new SettingsError('deleteModelFailed');
    this.reload();
    await this.refreshReadyModels();
    return result;
  }

  // ---------- 偏好 ----------

  applyPreference(key, value) {
    switch (key) {
      case 'theme':
        if (!THEMES[value]) return;
        this.theme = value;
        this.prefs.set('theme', value);
        this.onThemeChange?.(value);
        break;
      case 'textScale': {
        const num = Number(value);
        if (!Number.isFinite(num)) return;
        this.textScale = Math.round(Math.min(1.4, Math.max(1, num)) * 10) / 10;
        this.prefs.set('textScale', this.textScale);
        break;
      }
      case 'iconLocked':
        this.iconLocked = Boolean(value);
        this.prefs.set('iconLocked', this.iconLocked);
        break;
      case 'shortcutKey':
        if (!SHORTCUT_KEYS.includes(value)) return;
        this.shortcutKey = value;
        this.prefs.set('shortcutKey', value);
        this.onShortcutChange?.();
        break;
      case 'shortcutModifiers':
        if (!SHORTCUT_MODIFIERS.includes(value)) return;
        this.shortcutModifiers = value;
        this.prefs.set('shortcutModifiers', value);
        this.onShortcutChange?.();
        break;
      default:
        break;
    }
  }

  setShortcutError(message) {
    this.shortcutError = message || null;
    if (message) this.notice = message;
    this.emit();
  }

  setLoginStatus(status) {
    this.loginStatus = status;
    this.emit();
  }

  // ---------- 界面协作 ----------

  openSettings(tab = null) {
    if (tab) this.settingsTabRequest = tab;
    this.emit();
    this.onOpenSettings?.(tab);
    this.settingsTabRequest = null;
  }

  toggleSidebar() {
    this.sidebarVisible = !this.sidebarVisible;
    this.onLayoutChange?.();
    this.emit();
  }

  setSidebarVisible(visible) {
    if (this.sidebarVisible === visible) return;
    this.sidebarVisible = visible;
    this.onLayoutChange?.();
    this.emit();
  }

  focusSearch() {
    this.sidebarVisible = true;
    this.searchFocusRequest += 1;
    this.onLayoutChange?.();
    this.emit();
  }

  requestModelMenu() {
    if (this.isCurrentGenerating) return;
    this.modelMenuRequest += 1;
    this.emit();
  }

  clearNotice() {
    this.notice = null;
    this.emit();
  }

  requestHide() {
    this.onHide?.();
  }

  requestResetIconPosition() {
    this.onResetIconPosition?.();
  }

  // ---------- 发送与生成 ----------

  async confirmSending(provider) {
    if (ChatClient.isLocalEndpoint(provider.baseURL)) return true;
    const insecure = ChatClient.isInsecureEndpoint(provider.baseURL);
    // 明文 HTTP 的同意记录与普通公网地址分开，避免一次同意顺带覆盖到明文传输。
    const consentID = `${provider.id}|${provider.baseURL}${insecure ? '|insecure' : ''}`;
    const approved = this.prefs.get('approvedEndpoints', []);
    if (Array.isArray(approved) && approved.includes(consentID)) return true;
    if (!this.askUI) return true;
    const question = {
      kind: NOTICE_PROVIDER_CONSENT,
      provider: {
        id: provider.id, name: provider.name, baseURL: provider.baseURL, insecure,
      },
    };
    let agreed = false;
    try {
      agreed = Boolean(await this.askUI(question));
    } catch {
      agreed = false;
    }
    if (!agreed) return false;
    // 去重并封顶：长时间使用、频繁换地址时，同意记录不会无限膨胀。
    const previous = Array.isArray(approved) ? approved.filter((item) => typeof item === 'string' && item !== consentID) : [];
    this.prefs.set('approvedEndpoints', [...previous, consentID].slice(-APPROVED_ENDPOINT_LIMIT));
    return true;
  }

  async editAndResend(userMessage, newContent) {
    const trimmed = String(newContent ?? '').trim();
    if (this.isGenerating || this.isSwitchingConversation || this.isLoading) return;
    if (!trimmed && (!userMessage.attachments || userMessage.attachments.length === 0)) return;
    if (!this.selectedID) return;
    try {
      const removed = this.store.deleteMessagesAfter(this.selectedID, userMessage.id, false);
      this.attachments.remove(removed);
      const updated = { ...userMessage, content: trimmed };
      this.store.saveMessage(updated);
      const index = this.messages.findIndex((item) => item.id === userMessage.id);
      if (index >= 0) {
        this.messages = [...this.messages.slice(0, index), updated];
      }
      await this.send({ resendingUser: updated });
    } catch (error) {
      this.notice = errorText(error);
      this.emit();
    }
  }

  async send(options = {}) {
    const retrying = options.retrying || null;
    const resendingUser = options.resendingUser || null;
    if (this.isGenerating || this.isSwitchingConversation || this.isLoading) return;
    const currentConversation = this.selectedConversation;
    if (!currentConversation) return;
    const conversation = { ...currentConversation };
    let model = this.models.find((item) => item.id === (retrying?.modelID ?? conversation.modelID));
    const provider = model ? this.providers.find((item) => item.id === model.providerID) : null;
    const availability = this.modelAvailability(model);
    // 密钥状态以真正读取为准（缓存只用于菜单展示），避免缓存过期把已配置的用户挡在门外。
    if (!availability.usable && availability.reason !== 'missingKey') {
      const { message, action } = this.unavailableNotice(model);
      this.showNotice(message, action);
      return;
    }
    let input;
    let currentAttachments;
    let historySource;
    if (retrying) {
      if (retrying.role !== 'assistant' || retrying.status === 'generating') return;
      if (this.messages[this.messages.length - 1]?.id !== retrying.id) return;
      const user = this.messages.find((item) => item.turnID === retrying.turnID && item.role === 'user');
      if (!user) return;
      input = user.content;
      currentAttachments = user.attachments || [];
      historySource = this.messages.filter((item) => item.turnID !== retrying.turnID);
      model = { ...model, modelID: retrying.actualModel };
    } else if (resendingUser) {
      input = resendingUser.content;
      currentAttachments = resendingUser.attachments || [];
      historySource = this.messages.filter((item) => item.turnID !== resendingUser.turnID);
    } else {
      input = this.draft.trim();
      currentAttachments = this.draftAttachments;
      historySource = this.messages;
    }
    if (!input && currentAttachments.length === 0) return;
    try {
      const isLocal = ChatClient.isLocalEndpoint(provider.baseURL);
      const key = await this.secrets.read(keyReference(provider));
      if (!isLocal && (!key || !key.length)) {
        this.showNotice(`请先在设置中保存 ${provider.name} 的 API Key。`, { label: '去配置', tab: 'providers' });
        return;
      }
      const activeHistory = activeMessages(historySource);
      const hasAnyImage = currentAttachments.length > 0
        || activeHistory.some((item) => item.role === 'user' && (item.attachments?.length || 0) > 0);
      if (hasAnyImage && !model.supportsVision) throw new ChatError('visionUnsupported');
      const resolver = (attachment) => this.attachments.dataURI(attachment);
      const context = build(historySource, input, currentAttachments, {
        dataURIResolver: resolver,
        // DeepSeek 多轮对话要把上一轮的服务端工具块原样回传，其他服务商不带这些扩展字段。
        includeToolCalls: provider.kind === 'deepSeek',
      });
      const useThinking = Boolean(conversation.thinkingEnabled) && Boolean(model.supportsThinking);
      const useWebSearch = Boolean(conversation.webSearchEnabled) && this.canUseWebSearch(provider, model);
      const spec = ChatClient.buildRequest({
        provider, model, key, messages: context, thinkingEnabled: useThinking, webSearch: useWebSearch,
      });
      spec.modelID = model.id;
      spec.modelName = model.name;
      if (!(await this.confirmSending(provider))) return;
      this.notice = null; // 开始生成后清掉旧的配置/错误提示
      const turnID = retrying?.turnID || resendingUser?.turnID || newID();
      const user = retrying == null && resendingUser == null
        ? makeMessage({
          conversationID: conversation.id, turnID, role: 'user', content: input,
          providerID: provider.id, modelID: model.id, actualModel: model.modelID,
          attachments: currentAttachments,
        })
        : null;
      let answer = retrying
        ? { ...retrying }
        : makeMessage({
          conversationID: conversation.id, turnID, role: 'assistant', status: 'generating',
          providerID: provider.id, modelID: model.id, actualModel: model.modelID,
        });
      answer = {
        ...answer, content: '', reasoning: '', error: null, finishReason: null, totalTokens: null, status: 'generating',
        serverToolCalls: [], annotations: [],
      };
      conversation.updatedAt = new Date();
      if (!this.messages.some((item) => item.role === 'user')) {
        const rawTitle = input || '图片对话';
        conversation.title = Array.from(rawTitle).slice(0, 20).join('').replace(/\n/g, ' ');
      }
      if (retrying == null && resendingUser == null) {
        conversation.draft = '';
        if (this.draftTimer) { clearTimeout(this.draftTimer); this.draftTimer = null; }
        this.draft = '';
        this.draftAttachments = [];
        this.draftAttachmentsByConversation[conversation.id] = [];
        this.persistDraftAttachments();
      }
      this.activeConversationID = conversation.id;
      this.liveMessage = { ...answer };
      if (user) this.messages = [...this.messages, user];
      this.display({ ...answer });
      if (user) {
        const index = this.conversations.findIndex((item) => item.id === conversation.id);
        if (index >= 0) this.conversations[index] = { ...conversation };
      }
      this.emit();
      const controller = new AbortController();
      const generation = { controller, cancelled: false, conversationID: conversation.id, answer, promise: null };
      this.generation = generation;
      generation.promise = this.runGeneration(generation, { ...conversation }, user, answer, spec);
    } catch (error) {
      this.notice = errorText(error);
      this.emit();
    }
  }

  /**
   * 流式请求；若声明了联网工具却被服务商以 400/422 拒绝，且此时还没产出任何内容，
   * 就记住该模型不支持联网、去掉 tools 自动重发一次，保证用户至少能拿到回答。
   */
  async *streamWithFallback(spec, signal, answer) {
    try {
      yield* this.client.stream(spec, { signal });
    } catch (error) {
      const declared = Array.isArray(spec?.body?.tools) && spec.body.tools.length > 0;
      const produced = Boolean(answer?.content || answer?.reasoning
        || (Array.isArray(answer?.serverToolCalls) && answer.serverToolCalls.length));
      if (!declared || produced || !error || error.code !== 'http'
        || !isToolRejection(error.detail, error.body)) {
        throw error;
      }
      this.markWebSearchRejected(spec.modelID);
      const retry = { ...spec, body: { ...spec.body } };
      delete retry.body.tools;
      spec.webSearchDropped = true;
      yield* this.client.stream(retry, { signal });
    }
  }

  async runGeneration(generation, conversation, user, answer, spec) {
    const store = this.store;
    try {
      store.beginTurn(conversation, user, answer);
      this.reload();
      let renderedAt = 0;
      let savedAt = Date.now();
      for await (const event of this.streamWithFallback(spec, generation.controller.signal, answer)) {
        if (generation.cancelled) throw new CancelledError();
        if (event.type === 'text') answer.content += event.value;
        else if (event.type === 'reasoning') answer.reasoning += event.value;
        else if (event.type === 'toolEvent') answer.serverToolCalls = applyServerToolEvent(answer.serverToolCalls, event.value);
        else if (event.type === 'toolCalls') answer.serverToolCalls = normalizeServerToolCalls(event.value);
        else if (event.type === 'annotations') answer.annotations = Array.isArray(event.value) ? event.value : [];
        else if (event.type === 'finish') answer.finishReason = event.value;
        else if (event.type === 'usage') answer.totalTokens = event.value;
        const now = Date.now();
        // 窗口可见时保持 40ms 的流畅打字效果；后台生成（窗口收起）时降到 400ms，
        // 避免长时挂机时主进程与渲染层空转。
        const interval = !this.canBroadcast || this.canBroadcast() ? 40 : 400;
        if (now - renderedAt >= interval) {
          this.liveMessage = { ...answer };
          this.display({ ...answer });
          renderedAt = now;
          this.emitPatch(answer);
        }
        if (now - savedAt >= 700) {
          store.saveMessage(answer);
          savedAt = now;
        }
      }
      if (generation.cancelled) throw new CancelledError();
      if (!answer.content && !answer.reasoning) throw new ChatError('malformedStream');
      answer.status = 'complete';
      if (spec.webSearchDropped) {
        this.showNotice(
          `「${spec.modelName || '当前模型'}」不支持联网搜索，已自动关闭联网并重新回答；想要联网可换用 DeepSeek Flash。`,
          { label: '管理模型', tab: 'models' },
        );
      }
    } catch (error) {
      if (generation.cancelled || error instanceof CancelledError || (error && error.name === 'AbortError')) {
        answer.status = 'cancelled';
      } else {
        answer.status = 'failed';
        answer.error = friendlyError(error);
        // 声明了联网工具却被服务商拒绝时，给出可操作的提示而不是只丢一个 HTTP 400。
        if (spec.body && spec.body.tools && error && error.code === 'http'
          && (error.detail === 400 || error.detail === 422)) {
          answer.error += ' 若该模型或账号不支持联网搜索，请在输入框关闭「联网」开关后重试。';
        }
      }
    }
    this.liveMessage = { ...answer };
    this.display({ ...answer });
    this.emit();
    try {
      store.saveMessage(answer);
      this.reload();
    } catch (error) {
      this.notice = `回答保存失败：${errorText(error)}`;
    }
    this.display({ ...answer });
    this.emit();
    this.liveMessage = null;
    this.activeConversationID = null;
    this.generation = null;
    this.emit();
  }

  display(answer) {
    if (this.selectedID !== answer.conversationID) return;
    const index = this.messages.findIndex((item) => item.id === answer.id);
    if (index >= 0) {
      const next = this.messages.slice();
      next[index] = answer;
      this.messages = next;
    } else {
      this.messages = [...this.messages, answer];
    }
  }

  stop() {
    if (this.generation) {
      this.generation.cancelled = true;
      this.generation.controller.abort();
    }
  }

  async shutdown() {
    if (this.searchTimer) { clearTimeout(this.searchTimer); this.searchTimer = null; }
    if (this.generation) {
      this.generation.cancelled = true;
      this.generation.controller.abort();
      try { await this.generation.promise; } catch { /* 已取消 */ }
    }
    await this.flushDraft();
    // 未发送的草稿图片保留在磁盘与偏好中，下次启动恢复；不要在这里删除附件文件。
    if (this.selectedID) this.draftAttachmentsByConversation[this.selectedID] = this.draftAttachments;
    this.persistDraftAttachments();
  }
}

function AttachmentStoreIsImage(filePath) {
  const ext = path.extname(String(filePath || '')).replace('.', '').toLowerCase();
  return ['png', 'jpg', 'jpeg', 'bmp', 'gif', 'webp', 'ico'].includes(ext);
}

module.exports = {
  AppState, SHORTCUT_KEYS, SHORTCUT_MODIFIERS, NOTICE_PROVIDER_CONSENT, charCount,
};
