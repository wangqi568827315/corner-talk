'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { DatabaseSync } = require('node:sqlite');
const { ChatStore, makeSnippet } = require('../src/main/store');

function tempFile(name) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cornertalk-test-'));
  return path.join(dir, name);
}

test('数据库迁移、草稿、重试替换、停用保留历史及重启恢复（对齐 macOS core_tests.persistence）', () => {
  const file = tempFile('chat.sqlite');
  try {
    const store = new ChatStore({ path: file });
    const initial = store.snapshot();
    assert.equal(initial.providers.length, 2);
    assert.equal(initial.models.length, 2);
    assert.equal(initial.prompts.length, 4);

    const conversation = {
      id: 'conv-1', title: '新的对话', modelID: 'deepseek-flash', draft: '',
      createdAt: new Date(), updatedAt: new Date(), isPinned: false, thinkingEnabled: false,
    };
    const user = {
      id: 'u1', conversationID: conversation.id, turnID: 'turn', role: 'user', content: '你好 Swift 并发',
      reasoning: '', status: 'complete', providerID: 'deepseek', modelID: 'deepseek-flash',
      actualModel: 'deepseek-flash', createdAt: new Date(), error: null, finishReason: null, totalTokens: null, attachments: [],
    };
    const answer = {
      id: 'a1', conversationID: conversation.id, turnID: 'turn', role: 'assistant', content: '部分回答',
      reasoning: '', status: 'generating', providerID: 'deepseek', modelID: 'deepseek-flash',
      actualModel: 'deepseek-flash', createdAt: new Date(), error: null, finishReason: null, totalTokens: null, attachments: [],
    };
    store.beginTurn(conversation, user, answer);
    store.saveDraft('我的草稿', conversation.id);
    store.close();

    const reopened = new ChatStore({ path: file });
    const recovered = reopened.messages(conversation.id);
    assert.equal(recovered.length, 2);
    assert.equal(recovered.at(-1).status, 'interrupted');
    assert.ok(recovered.at(-1).error.includes('可手动重试'));
    assert.equal(reopened.snapshot().conversations[0].draft, '我的草稿');

    // 重试：同一助手消息原地替换，不产生新行
    answer.status = 'complete';
    answer.content = '重试成功';
    reopened.beginTurn(conversation, null, answer);
    assert.equal(reopened.messages(conversation.id).length, 2);
    assert.equal(reopened.messages(conversation.id).at(-1).content, '重试成功');
    // 全文检索：≥3 字符走 FTS5 trigram，1–2 字符走 LIKE 回退
    assert.equal(reopened.searchConversations('Swift')[0].conversationID, conversation.id);
    assert.equal(reopened.searchConversations('并发')[0].conversationID, conversation.id);
    assert.ok(reopened.searchConversations('重试')[0].snippet.includes('重试成功'));
    assert.equal(reopened.searchConversations('')[0], undefined);
    assert.deepEqual(reopened.searchConversations('不存在的词'), []);

    // 置顶排序优先于更新时间
    reopened.saveConversation({ ...conversation, isPinned: true });
    reopened.saveConversation({
      id: 'conv-2', title: '较新', modelID: 'deepseek-flash', draft: '',
      createdAt: new Date(), updatedAt: new Date(Date.now() + 60000), isPinned: false, thinkingEnabled: false,
    });
    assert.equal(reopened.snapshot().conversations[0].id, conversation.id);
    // 标题命中也进入结果
    assert.equal(reopened.searchConversations('较新')[0].conversationID, 'conv-2');

    // 停用模型不删除历史
    const model = reopened.snapshot().models.find((item) => item.id === 'deepseek-flash');
    reopened.saveModel({ ...model, enabled: false, isDefault: false });
    assert.equal(reopened.messages(conversation.id).at(-1).content, '重试成功');
    const afterDisable = reopened.snapshot().models.find((item) => item.id === 'deepseek-flash');
    assert.equal(afterDisable.enabled, false);
    assert.equal(afterDisable.isDefault, false);

    // 删除会话级联删除消息，并返回需要清理的附件列表
    const attachments = reopened.deleteConversation(conversation.id);
    assert.deepEqual(attachments, []);
    assert.deepEqual(reopened.messages(conversation.id), []);
    reopened.close();
  } finally {
    fs.rmSync(path.dirname(file), { recursive: true, force: true });
  }
});

test('v1 旧库升级至 v2_enhancements：保留历史数据并回填全文索引', () => {
  const file = tempFile('legacy.sqlite');
  try {
    const raw = new DatabaseSync(file);
    raw.exec(`
      CREATE TABLE schema_migrations (name TEXT PRIMARY KEY, appliedAt TEXT NOT NULL);
      CREATE TABLE providers (id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, baseURL TEXT NOT NULL, enabled BOOLEAN NOT NULL);
      CREATE TABLE models (id TEXT PRIMARY KEY, providerID TEXT NOT NULL REFERENCES providers(id) ON DELETE RESTRICT, name TEXT NOT NULL, modelID TEXT NOT NULL, enabled BOOLEAN NOT NULL, isDefault BOOLEAN NOT NULL, supportsThinking BOOLEAN NOT NULL);
      CREATE TABLE conversations (id TEXT PRIMARY KEY, title TEXT NOT NULL, modelID TEXT NOT NULL REFERENCES models(id) ON DELETE RESTRICT, draft TEXT NOT NULL, createdAt DATETIME NOT NULL, updatedAt DATETIME NOT NULL);
      CREATE TABLE messages (id TEXT PRIMARY KEY, conversationID TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE, turnID TEXT NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL, reasoning TEXT NOT NULL, status TEXT NOT NULL, providerID TEXT NOT NULL REFERENCES providers(id) ON DELETE RESTRICT, modelID TEXT NOT NULL REFERENCES models(id) ON DELETE RESTRICT, actualModel TEXT NOT NULL, createdAt DATETIME NOT NULL, error TEXT, finishReason TEXT, totalTokens INTEGER);
      INSERT INTO schema_migrations VALUES ('initial_schema', '2025-01-01T00:00:00Z');
      INSERT INTO providers VALUES ('deepseek', 'deepSeek', 'DeepSeek', 'https://api.deepseek.com', 1);
      INSERT INTO models VALUES ('deepseek-flash', 'deepseek', 'DeepSeek Flash', 'deepseek-flash', 1, 1, 1);
      INSERT INTO conversations VALUES ('legacy-conv', '旧版本对话', 'deepseek-flash', '旧草稿', '2025-01-01 00:00:00', '2025-01-01 00:00:00');
      INSERT INTO messages VALUES ('m1', 'legacy-conv', 't1', 'user', '历史迁移关键词测试', '', 'complete', 'deepseek', 'deepseek-flash', 'deepseek-flash', '2025-01-01 00:00:00', NULL, NULL, NULL);
    `);
    raw.close();

    const upgraded = new ChatStore({ path: file });
    const snap = upgraded.snapshot();
    assert.equal(snap.conversations[0].id, 'legacy-conv');
    assert.equal(snap.conversations[0].isPinned, false);
    assert.equal(snap.conversations[0].thinkingEnabled, false);
    assert.equal(snap.models[0].supportsVision, false);
    assert.equal(snap.prompts.length, 4);
    const messages = upgraded.messages('legacy-conv');
    assert.equal(messages[0].id, 'm1');
    assert.deepEqual(messages[0].attachments, []);
    assert.equal(upgraded.searchConversations('迁移关键词')[0].conversationID, 'legacy-conv');
    // 再次打开不重复迁移
    upgraded.close();
    const again = new ChatStore({ path: file });
    assert.equal(again.snapshot().prompts.length, 4);
    again.close();
  } finally {
    fs.rmSync(path.dirname(file), { recursive: true, force: true });
  }
});

test('旧库不存在 v1 迁移记录时按 v1 结构创建（不会重复执行 initial_schema）', () => {
  const file = tempFile('fresh.sqlite');
  try {
    const store = new ChatStore({ path: file });
    assert.equal(store.hasMigration('initial_schema'), true);
    assert.equal(store.hasMigration('v2_enhancements'), true);
    store.close();
  } finally {
    fs.rmSync(path.dirname(file), { recursive: true, force: true });
  }
});

test('附件随删除操作返回，便于清理文件', () => {
  const file = tempFile('attach.sqlite');
  try {
    const store = new ChatStore({ path: file });
    const now = new Date();
    store.saveConversation({ id: 'c1', title: '带图', modelID: 'deepseek-flash', draft: '', createdAt: now, updatedAt: now, isPinned: false, thinkingEnabled: false });
    const attachment = { id: 'att-1', filename: 'att-1.png', mimeType: 'image/png', width: 4, height: 4 };
    store.saveMessage({
      id: 'm1', conversationID: 'c1', turnID: 't1', role: 'user', content: '看图', reasoning: '', status: 'complete',
      providerID: 'deepseek', modelID: 'deepseek-flash', actualModel: 'deepseek-flash', createdAt: now,
      error: null, finishReason: null, totalTokens: null, attachments: [attachment],
    });
    assert.deepEqual(store.messages('c1')[0].attachments, [attachment]);
    // 分隔线不进入全文索引
    store.saveMessage({
      id: 'd1', conversationID: 'c1', turnID: 't2', role: 'divider', content: '', reasoning: '', status: 'complete',
      providerID: 'deepseek', modelID: 'deepseek-flash', actualModel: 'deepseek-flash', createdAt: now,
      error: null, finishReason: null, totalTokens: null, attachments: [],
    });
    assert.equal(store.searchConversations('看图')[0].conversationID, 'c1');
    const removed = store.deleteTurn('c1', 't1');
    assert.deepEqual(removed, [attachment]);
    assert.equal(store.messages('c1').length, 1);
    // 删除 divider 后 FTS 触发器仍工作
    store.deleteMessage('d1');
    store.saveMessage({
      id: 'm2', conversationID: 'c1', turnID: 't3', role: 'user', content: '更新后的检索词', reasoning: '', status: 'complete',
      providerID: 'deepseek', modelID: 'deepseek-flash', actualModel: 'deepseek-flash', createdAt: new Date(now.getTime() + 1000),
      error: null, finishReason: null, totalTokens: null, attachments: [],
    });
    store.saveMessage({
      id: 'm2', conversationID: 'c1', turnID: 't3', role: 'user', content: '再次更新检索词', reasoning: '', status: 'complete',
      providerID: 'deepseek', modelID: 'deepseek-flash', actualModel: 'deepseek-flash', createdAt: new Date(now.getTime() + 1000),
      error: null, finishReason: null, totalTokens: null, attachments: [],
    });
    assert.equal(store.searchConversations('再次更新')[0].conversationID, 'c1');
    assert.deepEqual(store.searchConversations('更新后的'), []);
    store.close();
  } finally {
    fs.rmSync(path.dirname(file), { recursive: true, force: true });
  }
});

test('服务商与模型规则：内置不可删、有引用不可删、默认模型唯一、指令校验', () => {
  const file = tempFile('providers.sqlite');
  try {
    const store = new ChatStore({ path: file });
    // 内置服务商不可删除
    assert.equal(store.deleteProvider('deepseek'), false);
    // 有模型引用的自定义服务商不可删除
    store.saveProvider({ id: 'local', kind: 'custom', name: 'Ollama', baseURL: 'http://localhost:11434/v1', enabled: true });
    store.saveModel({ id: 'local-1', providerID: 'local', name: 'Llama', modelID: 'llama3', enabled: true, isDefault: false, supportsThinking: false, supportsVision: false });
    assert.equal(store.providerInUse('local'), true);
    assert.equal(store.deleteProvider('local'), false);
    store.saveProvider({ id: 'empty', kind: 'custom', name: 'Empty', baseURL: 'https://example.com/v1', enabled: true });
    assert.equal(store.deleteProvider('empty'), true);

    // isDefault 唯一
    const pro = store.snapshot().models.find((item) => item.id === 'deepseek-pro');
    store.saveModel({ ...pro, isDefault: true });
    const models = store.snapshot().models;
    assert.equal(models.filter((m) => m.isDefault).length, 1);
    assert.equal(models.find((m) => m.id === 'deepseek-pro').isDefault, true);
    assert.equal(models.find((m) => m.id === 'deepseek-flash').isDefault, false);

    // 指令：增改删与恢复默认
    store.savePrompt({ id: 'p-x', title: '总结', subtitle: '', slashCommand: 'sum', symbol: 'doc', template: '请总结：', pinnedToWelcome: true, sortOrder: 9 });
    assert.equal(store.snapshot().prompts.length, 5);
    store.savePrompt({ id: 'p-x', title: '总结一下', subtitle: '', slashCommand: 'sum', symbol: 'doc', template: '请总结：', pinnedToWelcome: true, sortOrder: 9 });
    assert.equal(store.snapshot().prompts.find((p) => p.id === 'p-x').title, '总结一下');
    store.deletePrompt('p-x');
    assert.equal(store.snapshot().prompts.length, 4);
    store.deletePrompt('preset-tr');
    assert.equal(store.snapshot().prompts.length, 3);
    store.resetDefaultPrompts();
    assert.equal(store.snapshot().prompts.length, 4);
    store.close();
  } finally {
    fs.rmSync(path.dirname(file), { recursive: true, force: true });
  }
});

test('makeSnippet 截断上下文并加省略号', () => {
  const long = '前'.repeat(30) + '关键词' + '后'.repeat(40);
  const snippet = makeSnippet(long, '关键词');
  assert.ok(snippet.startsWith('…'));
  assert.ok(snippet.endsWith('…'));
  assert.ok(snippet.includes('关键词'));
  assert.equal(makeSnippet('短内容', '不存在'), '短内容');
  assert.equal(makeSnippet('', 'x'), '');
});

test('长时运行：同一 SQL 只准备一次语句，重复读写结果一致', () => {
  const file = tempFile('chat.sqlite');
  let store = null;
  try {
    store = new ChatStore({ path: file });
    const conversation = {
      id: 'conv-1', title: '缓存测试', modelID: 'deepseek-flash', draft: '',
      createdAt: new Date(), updatedAt: new Date(), isPinned: false, thinkingEnabled: false,
    };
    store.saveConversation(conversation);
    const message = {
      id: 'm1', conversationID: 'conv-1', turnID: 't1', role: 'user', content: '你好',
      reasoning: '', status: 'complete', providerID: 'deepseek', modelID: 'deepseek-flash',
      actualModel: 'deepseek-chat', createdAt: new Date(), error: null, finishReason: 'stop',
      totalTokens: 3, attachments: [], serverToolCalls: [], annotations: [],
    };
    const round = (i) => {
      store.saveDraft(`草稿 ${i}`, 'conv-1');
      store.saveMessage(message);
      store.snapshot();
      store.messages('conv-1');
      store.searchConversations('你好');
    };
    round(0);
    const cached = store.statements.size;
    assert.ok(cached > 0, '首次执行后应有缓存语句');
    for (let i = 1; i <= 30; i += 1) round(i);
    assert.equal(store.statements.size, cached, '重复 30 轮相同操作不应继续新增语句');
    assert.equal(store.messages('conv-1').length, 1);
    assert.equal(store.snapshot().conversations.find((item) => item.id === 'conv-1').draft, '草稿 30');

    store.close();
    assert.equal(store.statements.size, 0, '关闭时清空语句缓存');
    store = null;
  } finally {
    if (store) store.close();
    fs.rmSync(path.dirname(file), { recursive: true, force: true });
  }
});
