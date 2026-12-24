'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { AppState } = require('../src/main/state');
const { ChatStore } = require('../src/main/store');
const { Prefs } = require('../src/main/prefs');
const { ChatError, CancelledError, SettingsError } = require('../src/shared/errors');
const { ChatClient } = require('../src/shared/chat-client');

const defaultStream = async function* defaultStream(spec, { signal } = {}) {
  void spec; void signal;
  yield { type: 'reasoning', value: '先想一想' };
  yield { type: 'text', value: '回答' };
  yield { type: 'finish', value: 'stop' };
  yield { type: 'usage', value: 12 };
  yield { type: 'done' };
};

function createHarness(overrides = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cornertalk-state-'));
  const store = new ChatStore({ path: path.join(dir, 'chat.sqlite') });
  const prefs = new Prefs(path.join(dir, 'preferences.json'));
  const keys = new Map([['provider.deepseek', 'sk-test'], ['provider.doubao', 'sk-doubao']]);
  const secrets = {
    async read(ref) { return keys.has(ref) ? keys.get(ref) : null; },
    async save(value, ref) { keys.set(ref, value); },
    async remove(ref) { keys.delete(ref); },
  };
  const saved = [];
  let attachmentSeq = 0;
  const attachments = {
    maxAttachmentsPerMessage: 4,
    saveImage: () => {
      attachmentSeq += 1;
      return { id: `att-${attachmentSeq}`, filename: `att-${attachmentSeq}.png`, mimeType: 'image/png', width: 1, height: 1 };
    },
    savePath: (filePath) => {
      attachmentSeq += 1;
      return { id: `path-${attachmentSeq}`, filename: `path-${attachmentSeq}.png`, mimeType: 'image/png', width: 2, height: 2, from: filePath };
    },
    saveDataURL: () => {
      attachmentSeq += 1;
      return { id: `url-${attachmentSeq}`, filename: `url-${attachmentSeq}.png`, mimeType: 'image/png', width: 3, height: 3 };
    },
    dataURI: () => 'data:image/png;base64,AA==',
    remove: (list) => { saved.push(...(list || []).map((item) => item.filename)); },
    image: () => null,
  };
  const calls = { specs: [], asked: [], opens: [], copied: [], layout: 0, theme: [], shortcut: 0, states: [], iconStates: [], patches: [], listModels: [] };
  let streamImpl = overrides.stream || defaultStream;
  const client = {
    async *stream(spec, options) {
      calls.specs.push(spec);
      yield* streamImpl(spec, options);
    },
    async testConnection() { return 5; },
    async listModels(provider, key) {
      calls.listModels.push({ provider, key });
      return ['deepseek-chat', 'deepseek-reasoner'];
    },
  };
  let askImpl = overrides.askUI || (async () => true);
  let clipboardText = overrides.clipboardText || '';
  const clipboard = {
    readImage: () => ({ isEmpty: () => true }),
    readFiles: () => [],
    readText: () => clipboardText,
    writeText: (text) => { calls.copied.push(text); },
  };
  const state = new AppState({
    store, prefs, secrets, attachments, client, clipboard,
    askUI: (question) => { calls.asked.push(question); return askImpl(question); },
    onState: (snapshot) => { calls.states.push(snapshot); },
    canBroadcast: overrides.canBroadcast || null,
    onIconState: (snapshot) => { calls.iconStates.push(snapshot); },
    onPatch: overrides.onPatch ? (patch) => { calls.patches.push(patch); } : null,
    onOpenSettings: (tab) => { calls.opens.push(tab ?? null); },
    onThemeChange: (theme) => { calls.theme.push(theme); },
    onShortcutChange: () => { calls.shortcut += 1; },
    onLayoutChange: () => { calls.layout += 1; },
    version: '0.1.1-test',
  });
  return {
    state, store, prefs, keys, calls, dir, attachments, secrets, client, clipboard, removed: saved,
    setStream(fn) { streamImpl = fn; },
    setAsk(fn) { askImpl = fn; },
    setClipboardText(text) { clipboardText = text; },
    async cleanup() {
      await state.shutdown();
      store.close();
      fs.rmSync(dir, { recursive: true, force: true });
    },
  };
}

async function finish(state) {
  const generation = state.generation;
  if (generation && generation.promise) await generation.promise;
}

test('启动：创建新对话、默认模型与欢迎指令；发送后落库、标题取前 20 字并记录服务商同意', async () => {
  const h = createHarness();
  try {
    const { state, calls, prefs } = h;
    await state.load();
    assert.equal(state.isLoading, false);
    assert.equal(state.conversations.length, 1);
    assert.equal(state.selectedModel.id, 'deepseek-flash');
    assert.equal(state.enabledModels.length, 2);
    assert.equal(state.welcomePrompts.length, 3);
    assert.equal(state.providers.length, 2);
    assert.equal(state.messages.length, 0);

    state.setDraft('你好，帮我理一理思路');
    await state.send();
    await finish(state);
    assert.equal(state.messages.length, 2);
    const [user, answer] = state.messages;
    assert.equal(user.role, 'user');
    assert.equal(user.content, '你好，帮我理一理思路');
    assert.equal(answer.status, 'complete');
    assert.equal(answer.content, '回答');
    assert.equal(answer.reasoning, '先想一想');
    assert.equal(answer.finishReason, 'stop');
    assert.equal(answer.totalTokens, 12);
    assert.equal(answer.actualModel, 'deepseek-flash');
    assert.equal(state.selectedConversation.title, '你好，帮我理一理思路');
    assert.equal(state.draft, '');
    assert.equal(state.draftAttachments.length, 0);
    assert.equal(state.isGenerating, false);

    // 请求体：DeepSeek 流式带 stream_options，thinking 默认关闭，鉴权头带 Key
    assert.equal(calls.specs.length, 1);
    const spec = calls.specs[0];
    assert.equal(spec.url, 'https://api.deepseek.com/chat/completions');
    assert.equal(spec.headers.Authorization, 'Bearer sk-test');
    assert.deepEqual(spec.body.stream_options, { include_usage: true });
    assert.deepEqual(spec.body.thinking, { type: 'disabled' });
    assert.equal(spec.body.messages.at(-1).content, '你好，帮我理一理思路');

    // 首次公网发送会询问同意，并记录到偏好
    assert.equal(calls.asked.length, 1);
    assert.equal(calls.asked[0].kind, 'providerConsent');
    assert.equal(calls.asked[0].provider.id, 'deepseek');
    assert.deepEqual(prefs.get('approvedEndpoints'), ['deepseek|https://api.deepseek.com']);

    // 落盘：重新打开数据库仍存在，草稿已清空
    assert.equal(h.store.messages(state.selectedID).length, 2);
    assert.equal(h.store.snapshot().conversations[0].draft, '');
    assert.equal(state.selectedConversation.title.length, 10);
  } finally {
    await h.cleanup();
  }
});

test('标题超过 20 字时截断换行；第二轮携带历史上下文与思考开关，且不再重复询问同意', async () => {
  const h = createHarness();
  try {
    const { state, calls } = h;
    await state.load();
    state.setDraft('第一行标题\n第二行还有很长很长的内容需要被截断到二十个字以内');
    await state.send();
    await finish(state);
    assert.equal(state.selectedConversation.title, '第一行标题 第二行还有很长很长的内容需要');

    await state.toggleThinking();
    assert.equal(state.thinkingEnabled, true);
    state.setDraft('继续追问');
    await state.send();
    await finish(state);
    const spec = calls.specs.at(-1);
    assert.deepEqual(spec.body.thinking, { type: 'enabled' });
    const contents = spec.body.messages.map((m) => `${m.role}:${m.content}`);
    assert.deepEqual(contents, [
      'system:' + spec.body.messages[0].content,
      'user:第一行标题\n第二行还有很长很长的内容需要被截断到二十个字以内',
      'assistant:回答',
      'user:继续追问',
    ]);
    assert.equal(calls.asked.length, 1, '同一服务商地址只询问一次');
    assert.equal(state.messages.length, 4);
  } finally {
    await h.cleanup();
  }
});

test('缺少 API Key 时在聊天内提示并可一键去配置（不自动跳设置）；拒绝同意时不写入消息', async () => {
  const h = createHarness();
  try {
    const { state, calls, keys } = h;
    await state.load();
    keys.clear();
    state.setDraft('没有密钥');
    await state.send();
    await finish(state);
    assert.equal(state.messages.length, 0);
    assert.ok(state.notice.includes('请先在设置中保存 DeepSeek 的 API Key'));
    assert.deepEqual(state.noticeAction, { label: '去配置', tab: 'providers' });
    assert.equal(calls.opens.length, 0);

    // 恢复密钥但拒绝公网同意
    keys.set('provider.deepseek', 'sk-test');
    h.setAsk(async () => false);
    state.setDraft('不同意');
    await state.send();
    await finish(state);
    assert.equal(state.messages.length, 0);
    assert.equal(state.draft, '不同意');
    assert.equal(state.selectedConversation.title, '新的对话');
    assert.equal(calls.asked.length, 1);
    assert.equal(h.prefs.get('approvedEndpoints', undefined), undefined);

    // 同意后正常发送并记录
    h.setAsk(async () => true);
    await state.send();
    await finish(state);
    assert.equal(state.messages.length, 2);
    assert.deepEqual(h.prefs.get('approvedEndpoints'), ['deepseek|https://api.deepseek.com']);
  } finally {
    await h.cleanup();
  }
});

test('本机模型免 Key 免同意；不支持的字段不发送；图片在未开启 Vision 时报错', async () => {
  const h = createHarness();
  try {
    const { state, calls, keys } = h;
    await state.load();
    keys.clear();
    // 添加本机服务商与不支持思考的模型，并设为当前模型
    await state.saveProvider({ id: 'local', kind: 'custom', name: 'Ollama', baseURL: 'http://localhost:11434/v1', enabled: true }, '');
    await state.saveModel({ id: 'local-model', providerID: 'local', name: 'Llama', modelID: 'llama3', enabled: true, isDefault: false, supportsThinking: false, supportsVision: false });
    await state.switchModel('local-model', false);
    state.setDraft('本机试试');
    await state.send();
    await finish(state);
    assert.equal(calls.asked.length, 0);
    const spec = calls.specs.at(-1);
    assert.equal(spec.url, 'http://localhost:11434/v1/chat/completions');
    assert.equal(spec.headers.Authorization, undefined);
    assert.equal(spec.body.thinking, undefined);
    assert.equal(spec.body.stream_options, undefined);

    // 附加图片但模型未开启 Vision
    state.addAttachmentFromPath('picture.png');
    assert.equal(state.draftAttachments.length, 1);
    state.setDraft('看看这张图');
    await state.send();
    await finish(state);
    assert.equal(state.messages.length, 2, '图片被拒绝，不产生新消息');
    assert.ok(state.notice.includes('当前模型未开启图片输入'));
  } finally {
    await h.cleanup();
  }
});

test('停止生成：保留部分内容并标记 cancelled，后续上下文不包含被停止的轮次', async () => {
  const h = createHarness();
  try {
    const { state, calls } = h;
    await state.load();
    h.setStream(async function* stalled(spec, { signal } = {}) {
      void spec;
      yield { type: 'text', value: '部分内容' };
      await new Promise((_resolve, reject) => {
        if (!signal) { reject(new Error('missing signal')); return; }
        if (signal.aborted) { reject(new CancelledError()); return; }
        signal.addEventListener('abort', () => reject(new CancelledError()), { once: true });
      });
    });
    state.setDraft('会被停止的问题');
    await state.send();
    const generation = state.generation;
    assert.ok(generation);
    assert.equal(state.isCurrentGenerating, true);
    await new Promise((resolve) => setTimeout(resolve, 30));
    state.stop();
    await generation.promise;
    await finish(state);
    assert.equal(state.isGenerating, false);
    const answer = state.messages.at(-1);
    assert.equal(answer.status, 'cancelled');
    assert.equal(answer.content, '部分内容');

    // 下一轮不再携带 cancelled 的轮次
    h.setStream(async function* ok() {
      yield { type: 'text', value: '新的回答' };
      yield { type: 'finish', value: 'stop' };
      yield { type: 'done' };
    });
    state.setDraft('新问题');
    await state.send();
    await finish(state);
    const spec = calls.specs.at(-1);
    assert.equal(spec.body.messages.length, 2);
    assert.equal(spec.body.messages[1].content, '新问题');
    assert.equal(state.messages.at(-1).status, 'complete');
    assert.equal(state.messages.at(-1).content, '新的回答');
  } finally {
    await h.cleanup();
  }
});

test('失败不自动重试；手动重试原地替换失败回答并恢复完成状态', async () => {
  const h = createHarness();
  try {
    const { state, calls } = h;
    await state.load();
    h.setStream(async function* failing() {
      yield { type: 'text', value: '半截' };
      throw new ChatError('rateLimited');
    });
    state.setDraft('会失败的问题');
    await state.send();
    await finish(state);
    assert.equal(calls.specs.length, 1, '失败不自动重试');
    let messages = state.messages;
    assert.equal(messages.length, 2);
    assert.equal(messages[1].status, 'failed');
    assert.equal(messages[1].content, '半截');
    assert.equal(messages[1].error, '服务商请求限流或额度不足，请稍后手动重试。');

    h.setStream(async function* recovered() {
      yield { type: 'text', value: '这次成功了' };
      yield { type: 'finish', value: 'stop' };
      yield { type: 'done' };
    });
    const failed = state.messages.at(-1);
    await state.send({ retrying: failed });
    await finish(state);
    messages = state.messages;
    assert.equal(messages.length, 2, '重试替换原消息，不新增行');
    assert.equal(messages[1].id, failed.id);
    assert.equal(messages[1].status, 'complete');
    assert.equal(messages[1].content, '这次成功了');
    assert.equal(messages[1].error, null);
    // 重试请求的上下文不包含失败轮次本身
    const spec = calls.specs.at(-1);
    assert.equal(spec.body.messages.length, 2);
    assert.equal(spec.body.messages[1].content, '会失败的问题');
  } finally {
    await h.cleanup();
  }
});

test('编辑重发：删除其后所有消息并重新生成；开启新上下文只携带分隔线之后的内容', async () => {
  const h = createHarness();
  try {
    const { state, calls } = h;
    await state.load();
    state.setDraft('第一问');
    await state.send();
    await finish(state);
    state.setDraft('第二问');
    await state.send();
    await finish(state);
    assert.equal(state.messages.length, 4);

    const firstUser = state.messages.find((item) => item.role === 'user');
    await state.editAndResend(firstUser, '改写后的第一问');
    await finish(state);
    assert.equal(state.messages.length, 2);
    assert.equal(state.messages[0].id, firstUser.id);
    assert.equal(state.messages[0].content, '改写后的第一问');
    assert.equal(state.messages[1].status, 'complete');
    assert.equal(calls.specs.at(-1).body.messages.at(-1).content, '改写后的第一问');

    // 插入分隔线后，之前的对话不进入上下文
    await state.insertContextDivider();
    assert.equal(state.messages.at(-1).role, 'divider');
    assert.equal(state.messages.length, 3);
    state.setDraft('分隔线之后的新问题');
    await state.send();
    await finish(state);
    const spec = calls.specs.at(-1);
    assert.equal(spec.body.messages.length, 2);
    assert.equal(spec.body.messages[1].content, '分隔线之后的新问题');
    assert.ok(!spec.body.messages.some((m) => String(m.content).includes('改写后的第一问')));
    // 连续分隔线不重复插入
    await state.deleteTurn(state.messages.at(-1).turnID);
    await state.insertContextDivider();
    await state.insertContextDivider();
    assert.equal(state.messages.filter((m) => m.role === 'divider').length, 1);
  } finally {
    await h.cleanup();
  }
});

test('附件：剪贴板文本转引用块、服务文本并入草稿、超限提示与移除', async () => {
  const h = createHarness({ clipboardText: '第一行\n第二行' });
  try {
    const { state, calls } = h;
    await state.load();
    state.pasteClipboardIntoDraft();
    assert.equal(state.draft, '> 第一行\n> 第二行\n\n');

    state.receiveServiceText('来自其他应用的文字');
    // 与 macOS 版一致：草稿已有内容时直接追加 "\n\n" + 文本
    assert.equal(state.draft, '> 第一行\n> 第二行\n\n\n\n来自其他应用的文字');

    for (let i = 0; i < 4; i += 1) state.addAttachmentFromDataURL('data:image/png;base64,AA==');
    assert.equal(state.draftAttachments.length, 4);
    state.addAttachmentFromPath('fifth.png');
    assert.equal(state.draftAttachments.length, 4);
    assert.ok(state.notice.includes('单条消息最多附加 4 张图片'));
    state.removeDraftAttachment(state.draftAttachments[0].id);
    assert.equal(state.draftAttachments.length, 3);

    h.setClipboardText('');
    state.pasteClipboardIntoDraft();
    assert.ok(state.notice.includes('剪贴板中没有可带入的文字或图片'));
    void calls;
  } finally {
    await h.cleanup();
  }
});

test('导出与复制 Markdown、偏好设置与界面协作回调', async () => {
  const h = createHarness();
  try {
    const { state, calls, prefs } = h;
    await state.load();
    state.setDraft('写一句话');
    await state.send();
    await finish(state);
    const exported = await state.exportMarkdown();
    assert.equal(exported.title, '写一句话');
    assert.ok(exported.markdown.startsWith('# 写一句话\n'));
    assert.ok(exported.markdown.includes('## 你\n\n写一句话'));
    assert.ok(exported.markdown.includes('## CornerTalk (`deepseek-flash`)'));
    assert.ok(exported.markdown.includes('<summary>深度思考</summary>'));
    assert.ok(exported.markdown.includes('回答'));
    await state.copyMarkdown();
    assert.equal(calls.copied.length, 1);
    assert.ok(calls.copied[0].includes('# 写一句话'));
    assert.ok(state.notice.includes('已将整段对话复制为 Markdown'));

    // 偏好
    state.applyPreference('theme', 'graphite');
    assert.equal(state.theme, 'graphite');
    assert.deepEqual(calls.theme, ['graphite']);
    state.applyPreference('theme', 'unknown');
    assert.equal(state.theme, 'graphite');
    state.applyPreference('textScale', 9);
    assert.equal(state.textScale, 1.4);
    state.applyPreference('textScale', 0.1);
    assert.equal(state.textScale, 1);
    state.applyPreference('textScale', 'abc');
    assert.equal(state.textScale, 1);
    state.applyPreference('iconLocked', false);
    assert.equal(prefs.get('iconLocked'), false);
    state.applyPreference('shortcutKey', 'Enter');
    state.applyPreference('shortcutModifiers', 'CtrlShift');
    assert.equal(state.shortcutKey, 'Enter');
    assert.equal(state.shortcutModifiers, 'CtrlShift');
    assert.equal(calls.shortcut, 2);
    state.applyPreference('shortcutKey', 'F12');
    state.applyPreference('shortcutModifiers', 'Meta');
    assert.equal(state.shortcutKey, 'Enter');
    assert.equal(state.shortcutModifiers, 'CtrlShift');
    assert.equal(calls.shortcut, 2);

    // 界面协作
    const layoutBefore = calls.layout;
    state.toggleSidebar();
    assert.equal(state.sidebarVisible, true);
    assert.equal(calls.layout, layoutBefore + 1);
    state.toggleSidebar();
    assert.equal(state.sidebarVisible, false);
    state.focusSearch();
    assert.equal(state.sidebarVisible, true);
    assert.equal(state.searchFocusRequest, 1);
    const menuBefore = state.modelMenuRequest;
    state.requestModelMenu();
    assert.equal(state.modelMenuRequest, menuBefore + 1);
    state.openSettings('models');
    assert.equal(calls.opens.at(-1), 'models');
    assert.equal(state.settingsTabRequest, null);
    state.setShortcutError('快捷键被占用');
    assert.equal(state.shortcutError, '快捷键被占用');
    assert.ok(state.notice.includes('被占用'));
    state.clearNotice();
    assert.equal(state.notice, null);
  } finally {
    await h.cleanup();
  }
});

test('设置校验：服务商地址、模型空值、重复触发词、测试连接缺 Key', async () => {
  const h = createHarness();
  try {
    const { state } = h;
    await state.load();
    await assert.rejects(state.saveProvider({ id: 'bad', kind: 'custom', name: '', baseURL: 'https://example.com' }, ''),
      (error) => error instanceof SettingsError && error.code === 'emptyProviderName');
    // 远程明文 HTTP 现在可解析，但必须先由界面取得用户同意
    await assert.rejects(state.saveProvider({ id: 'bad', kind: 'custom', name: 'Bad', baseURL: 'http://example.com' }, ''),
      (error) => error instanceof SettingsError && error.code === 'insecureURL');
    await assert.rejects(state.saveProvider({ id: 'bad', kind: 'custom', name: 'Bad', baseURL: 'http://example.com' }, '', false, { allowInsecure: false }),
      (error) => error instanceof SettingsError && error.code === 'insecureURL');
    await assert.rejects(state.saveProvider({ id: 'bad', kind: 'custom', name: 'Bad', baseURL: 'http://ai-m t/v1' }, '', false, { allowInsecure: true }),
      (error) => error instanceof ChatError && error.code === 'urlWhitespace');
    await assert.rejects(state.saveModel({ id: 'x', providerID: 'deepseek', name: ' ', modelID: 'm' }),
      (error) => error instanceof SettingsError && error.code === 'emptyModel');
    await assert.rejects(state.saveModel({ id: 'x', providerID: 'deepseek', name: 'X', modelID: '' }),
      (error) => error instanceof SettingsError && error.code === 'emptyModel');
    await assert.rejects(state.savePrompt({ id: 'p', title: '标题', slashCommand: 'idea', template: '内容' }),
      (error) => error instanceof SettingsError && error.code === 'duplicateCommand');
    await assert.rejects(state.savePrompt({ id: 'p', title: '标题', slashCommand: 'has space', template: '内容' }),
      (error) => error instanceof SettingsError && error.code === 'invalidPrompt');
    await state.savePrompt({ id: 'p-new', title: '新指令', slashCommand: '/sum', subtitle: '', template: '请总结：', pinnedToWelcome: true });
    assert.ok(state.prompts.some((item) => item.id === 'p-new' && item.slashCommand === 'sum'));
    assert.equal(state.welcomePrompts.length, 4);

    h.keys.clear();
    const provider = state.providers.find((item) => item.id === 'deepseek');
    const model = state.models.find((item) => item.id === 'deepseek-flash');
    await assert.rejects(state.testConnection(provider, model, ''),
      (error) => error instanceof SettingsError && error.code === 'missingKey');
    assert.equal(await state.testConnection(provider, model, 'sk-temp'), 5);
    assert.equal(await state.hasProviderKey(provider), false);

    // 保存密钥后可读取并加密保存；移除密钥
    await state.saveProvider({ ...provider, name: 'DeepSeek', baseURL: 'https://api.deepseek.com' }, 'sk-new');
    assert.equal(await state.hasProviderKey(provider), true);
    await state.saveProvider({ ...provider }, '', true);
    assert.equal(await state.hasProviderKey(provider), false);

    // 自定义服务商删除规则
    await state.saveProvider({ id: 'custom-1', kind: 'custom', name: 'My', baseURL: 'https://example.com/v1', enabled: true }, 'sk-custom');
    assert.equal(await state.deleteProvider('custom-1'), true);
    assert.equal(await state.deleteProvider('deepseek'), false);
    assert.ok(!state.providers.some((p) => p.id === 'custom-1'));
  } finally {
    await h.cleanup();
  }
});

test('检测可用模型：优先使用输入框 Key，其次读取已保存 Key，缺 Key 与非法地址报错', async () => {
  const h = createHarness();
  try {
    const { state, calls, keys } = h;
    await state.load();
    const provider = state.providers.find((item) => item.id === 'deepseek');

    const withPending = await state.listProviderModels({ ...provider, name: ' DeepSeek ', baseURL: ' https://api.deepseek.com ' }, ' sk-typed ');
    assert.deepEqual(withPending, ['deepseek-chat', 'deepseek-reasoner']);
    assert.equal(calls.listModels[0].key, 'sk-typed');
    assert.equal(calls.listModels[0].provider.baseURL, 'https://api.deepseek.com');

    await state.listProviderModels(provider, '');
    assert.equal(calls.listModels[1].key, keys.get('provider.deepseek'));

    // 本机地址免密钥
    const local = { id: 'ollama', kind: 'custom', name: 'Ollama', baseURL: 'http://localhost:11434/v1', enabled: true };
    await state.listProviderModels(local, '');
    assert.equal(calls.listModels[2].key, null);

    keys.clear();
    await assert.rejects(state.listProviderModels(provider, ''),
      (error) => error instanceof SettingsError && error.code === 'missingKey');
    await assert.rejects(state.listProviderModels({ ...provider, baseURL: 'http://example.com/v1' }, 'sk'),
      (error) => error instanceof SettingsError && error.code === 'insecureURL');
    await assert.deepEqual(
      await state.listProviderModels({ ...provider, baseURL: 'http://example.com/v1' }, 'sk', { allowInsecure: true }),
      ['deepseek-chat', 'deepseek-reasoner'],
    );
  } finally {
    await h.cleanup();
  }
});

test('远程明文 HTTP：未确认时保存/检测被拒，确认后可保存、检测并发送，同意记录带 insecure 标记', async () => {
  const h = createHarness();
  try {
    const { state, calls, prefs } = h;
    await state.load();

    const remote = { id: 'custom-remote', kind: 'custom', name: '内网模型', baseURL: 'http://ai-m.internal:8000/v1', enabled: true };
    await assert.rejects(state.saveProvider(remote, 'sk-remote'),
      (error) => error instanceof SettingsError && error.code === 'insecureURL');
    assert.equal(state.providers.some((item) => item.id === 'custom-remote'), false);

    // 界面确认后带 allowInsecure 保存；地址里的脏字符会被清理
    await state.saveProvider({ ...remote, baseURL: '  http：／／ai-m.internal:8000/v1  ' }, 'sk-remote', false, { allowInsecure: true });
    const saved = state.providers.find((item) => item.id === 'custom-remote');
    assert.equal(saved.baseURL, 'http://ai-m.internal:8000/v1');

    // 已按该地址保存过 → 之后的检测 / 测试不再重复索要同意
    assert.deepEqual(await state.listProviderModels(saved, ''), ['deepseek-chat', 'deepseek-reasoner']);
    assert.equal(await state.testConnection(saved, state.models[0], ''), 5);

    await state.saveModel({
      id: 'remote-model', providerID: 'custom-remote', name: '内网模型', modelID: 'qwen-plus',
      enabled: true, isDefault: false, supportsThinking: false, supportsVision: false,
    });
    await state.switchModel('remote-model', true);
    state.setDraft('你好');
    await state.send();
    await finish(state);

    assert.equal(state.messages.at(-1).status, 'complete');
    assert.equal(calls.asked.at(-1).provider.insecure, true, '发送确认要带上明文标记');
    assert.equal(calls.specs.at(-1).url, 'http://ai-m.internal:8000/v1/chat/completions');
    assert.deepEqual(prefs.get('approvedEndpoints'), ['custom-remote|http://ai-m.internal:8000/v1|insecure']);

    // 改成本机地址或 HTTPS 后不再需要确认
    await state.saveProvider({ ...saved, baseURL: 'https://ai-m.internal/v1' }, '');
    assert.equal(ChatClient.isInsecureEndpoint(state.providers.find((item) => item.id === 'custom-remote').baseURL), false);
  } finally {
    await h.cleanup();
  }
});

test('删除模型：历史对话与消息迁移到接替模型，默认模型继任，最后一个模型不可删除', async () => {
  const h = createHarness();
  try {
    const { state, store } = h;
    await state.load();
    await state.saveModel({
      id: 'custom-x', providerID: 'deepseek', name: '自定义模型', modelID: 'x-model',
      enabled: true, isDefault: true, supportsThinking: false, supportsVision: false,
    });
    assert.equal(state.models.find((item) => item.isDefault).id, 'custom-x');
    await state.newConversation();
    assert.equal(state.selectedModel.id, 'custom-x');
    state.setDraft('用自定义模型发一条');
    await state.send();
    await finish(state);
    const before = store.messages(state.selectedID);
    assert.equal(before.length, 2);
    assert.ok(before.every((item) => item.modelID === 'custom-x'));

    const result = await state.deleteModel('custom-x');
    assert.equal(result.removed, true);
    assert.equal(result.fallbackID, 'deepseek-flash');
    assert.ok(result.movedConversations >= 1);
    assert.equal(result.movedMessages, 2);
    assert.equal(state.models.some((item) => item.id === 'custom-x'), false);
    // 被删的是默认模型时由接替模型继任默认
    assert.equal(state.models.find((item) => item.isDefault).id, 'deepseek-flash');
    // 对话与消息的引用已迁移，消息仍保留 actualModel 用于历史展示
    const afterConversations = store.snapshot().conversations;
    assert.ok(afterConversations.every((item) => item.modelID !== 'custom-x'));
    const after = store.messages(state.selectedID);
    assert.ok(after.every((item) => item.modelID === 'deepseek-flash' && item.actualModel === 'x-model'));
    // 新对话默认使用接替模型
    await state.newConversation();
    assert.equal(state.selectedModel.id, 'deepseek-flash');

    // 正在生成的模型不可删除
    state.activeConversationID = 'busy-conv';
    state.liveMessage = { modelID: 'deepseek-pro' };
    await assert.rejects(state.deleteModel('deepseek-pro'),
      (error) => error instanceof SettingsError && error.code === 'modelBusy');
    state.activeConversationID = null;
    state.liveMessage = null;
  } finally {
    await h.cleanup();
  }
});

test('删除模型：只剩最后一个模型时拒绝', async () => {
  const h = createHarness();
  try {
    const { state } = h;
    await state.load();
    await state.deleteModel('deepseek-flash');
    assert.deepEqual(state.models.map((item) => item.id), ['deepseek-pro']);
    assert.equal(state.models[0].isDefault, true);
    await assert.rejects(state.deleteModel('deepseek-pro'),
      (error) => error instanceof SettingsError && error.code === 'lastModel');
    await assert.rejects(state.deleteModel('missing-model'),
      (error) => error instanceof SettingsError && error.code === 'modelNotFound');
  } finally {
    await h.cleanup();
  }
});

test('退出时保留未发送的草稿图片，下次启动恢复到对应对话', async () => {
  const h = createHarness();
  try {
    const { state, store, prefs, attachments, secrets, client, clipboard, keys } = h;
    await state.load();
    state.addAttachmentImage({ isEmpty: () => false });
    state.setDraft('带图的草稿');
    assert.equal(state.draftAttachments.length, 1);
    const filename = state.draftAttachments[0].filename;
    await state.shutdown();
    // 退出流程不能删除草稿附件文件
    assert.equal(h.removed.includes(filename), false);
    assert.deepEqual(state.draftAttachments.map((item) => item.filename), [filename]);

    const state2 = new AppState({
      store, prefs, secrets, attachments, client, clipboard,
      askUI: async () => true, version: 'test',
    });
    await state2.load();
    assert.ok(state2.conversations.length >= 1);
    assert.equal(state2.draft, '带图的草稿');
    assert.deepEqual(state2.draftAttachments.map((item) => item.filename), [filename]);
    await state2.shutdown();
  } finally {
    await h.cleanup();
  }
});

test('默认模型自动切换：内置默认模型没配密钥时，保存自定义服务商密钥与新增模型后改用它', async () => {
  const h = createHarness();
  try {
    const { state, keys } = h;
    await state.load();
    // 内置默认模型 deepseek-flash 有测试密钥；清空后新增自定义模型应成为默认
    keys.clear();
    await state.saveProvider({ id: 'custom-p', kind: 'custom', name: '自定义', baseURL: 'https://api.example.com/v1', enabled: true }, 'sk-custom', false);
    assert.equal(state.models.find((item) => item.isDefault).id, 'deepseek-flash');
    await state.saveModel({
      id: 'custom-m', providerID: 'custom-p', name: '自定义模型', modelID: 'custom-model',
      enabled: true, isDefault: false, supportsThinking: false, supportsVision: false,
    });
    assert.equal(state.models.find((item) => item.isDefault).id, 'custom-m');
    // 当前空白对话也会自动切到可用模型，避免仍落在没有密钥的 DeepSeek 上
    assert.equal(state.selectedModel.id, 'custom-m');
    // 再给 DeepSeek 保存密钥，默认模型仍然保持在已可用的自定义模型上
    await state.saveProvider({ ...state.providers.find((item) => item.id === 'deepseek') }, 'sk-test', false);
    assert.equal(state.models.find((item) => item.isDefault).id, 'custom-m');
  } finally {
    await h.cleanup();
  }
});

test('长时运行：窗口全部收起时不构造全量快照，只推图标需要的字段', async () => {
  let visible = true;
  const h = createHarness({ canBroadcast: () => visible });
  try {
    const { state, calls } = h;
    await state.load();
    const statesWhenVisible = calls.states.length;
    assert.ok(statesWhenVisible > 0, '窗口可见时应推送完整快照');
    assert.ok(calls.states[calls.states.length - 1].messages, '完整快照包含消息列表');

    // 窗口收起（后台挂机）：不再构造全量快照，只推图标状态
    visible = false;
    calls.states.length = 0;
    calls.iconStates.length = 0;
    state.emit();
    assert.equal(calls.states.length, 0, '不可见时不应推送完整快照');
    assert.equal(calls.iconStates.length, 1, '仍应更新悬浮图标');
    assert.deepEqual(Object.keys(calls.iconStates[0]).sort(), ['iconLocked', 'isCurrentGenerating', 'isGenerating', 'theme']);

    // 后台生成时同样只推图标，且能看到「生成中」
    state.setDraft('后台挂机时发一条');
    await state.send();
    await finish(state);
    assert.ok(calls.iconStates.some((item) => item.isGenerating === true), '后台生成时图标应显示生成中');
    assert.equal(calls.states.length, 0, '后台生成期间不应推送完整快照');

    // 窗口重新显示后恢复正常推送
    visible = true;
    state.emit();
    assert.equal(calls.states.length, 1);
  } finally {
    await h.cleanup();
  }
});

test('长时运行：已同意发送的地址记录去重并封顶', async () => {
  const h = createHarness();
  try {
    const { state, prefs } = h;
    await state.load();
    // 反复对同一地址同意：记录不重复
    for (let i = 0; i < 3; i += 1) {
      prefs.set('approvedEndpoints', []);
      assert.equal(await state.confirmSending({ id: 'p1', name: 'P', baseURL: 'https://a.example.com/v1' }), true);
    }
    assert.deepEqual(prefs.get('approvedEndpoints'), ['p1|https://a.example.com/v1']);

    // 大量不同地址：只保留最近 64 条，不会无限膨胀
    prefs.set('approvedEndpoints', []);
    for (let i = 0; i < 80; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      await state.confirmSending({ id: 'p', name: 'P', baseURL: `https://h${i}.example.com/v1` });
    }
    const approved = prefs.get('approvedEndpoints');
    assert.equal(approved.length, 64);
    assert.equal(approved[approved.length - 1], 'p|https://h79.example.com/v1');
    assert.ok(!approved.includes('p|https://h0.example.com/v1'), '最早的记录应被淘汰');
  } finally {
    await h.cleanup();
  }
});

test('长时运行：流式生成期间只推补丁，不重发全量快照', async () => {
  const h = createHarness({
    onPatch: () => {},
    stream: async function* slowStream(spec, { signal } = {}) {
      void spec; void signal;
      for (let i = 0; i < 30; i += 1) {
        yield { type: 'text', value: `片段${i} ` };
        // eslint-disable-next-line no-await-in-loop
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
      yield { type: 'finish', value: 'stop' };
      yield { type: 'done' };
    },
  });
  try {
    const { state, calls } = h;
    await state.load();
    calls.states.length = 0;
    calls.patches.length = 0;
    state.setDraft('流式补丁测试');
    await state.send();
    await finish(state);

    assert.ok(calls.patches.length >= 3, `流式期间应推送补丁，实际 ${calls.patches.length}`);
    assert.ok(calls.patches.every((patch) => patch.message && patch.message.role === 'assistant'), '补丁只带正在生成的回答');
    assert.ok(calls.patches.every((patch) => Number.isFinite(patch.seq)), '补丁带序号用于丢弃过期帧');
    assert.ok(calls.states.length <= 6, `全量快照只应在开始与结束时推送，实际 ${calls.states.length}`);

    const avg = (list) => list.reduce((sum, item) => sum + JSON.stringify(item).length, 0) / Math.max(1, list.length);
    assert.ok(avg(calls.patches) < avg(calls.states), '单帧补丁应明显小于全量快照');
  } finally {
    await h.cleanup();
  }
});
