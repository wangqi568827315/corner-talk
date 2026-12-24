'use strict';

const fs = require('fs');
const path = require('path');
const { DatabaseSync } = require('node:sqlite');
const { DEFAULT_PROVIDERS, DEFAULT_MODELS, DEFAULT_PROMPTS } = require('../shared/records');

const bool = (value) => (value ? 1 : 0);
const iso = (value) => (value instanceof Date ? value.toISOString() : new Date(value).toISOString());
const date = (value) => (value instanceof Date ? value : new Date(value));

function makeSnippet(content, needle) {
  const single = String(content).replace(/\n/g, ' ').replace(/\r/g, ' ');
  const idx = single.toLowerCase().indexOf(needle.toLowerCase());
  const chars = Array.from(single);
  if (idx < 0) return chars.slice(0, 48).join('');
  const before = Array.from(single.slice(0, idx)).length;
  const needleLength = Array.from(needle).length;
  const start = Math.max(0, before - 14);
  const end = Math.min(chars.length, before + needleLength + 28);
  const prefix = start > 0 ? '…' : '';
  const suffix = end < chars.length ? '…' : '';
  return prefix + chars.slice(start, end).join('') + suffix;
}

const SCHEMA = {
  providers: ['id', 'kind', 'name', 'baseURL', 'enabled'],
  models: ['id', 'providerID', 'name', 'modelID', 'enabled', 'isDefault', 'supportsThinking', 'supportsVision'],
  conversations: ['id', 'title', 'modelID', 'draft', 'createdAt', 'updatedAt', 'isPinned', 'thinkingEnabled', 'webSearchEnabled'],
  messages: ['id', 'conversationID', 'turnID', 'role', 'content', 'reasoning', 'status', 'providerID', 'modelID',
    'actualModel', 'createdAt', 'error', 'finishReason', 'totalTokens', 'attachments', 'serverToolCalls', 'annotations'],
  prompts: ['id', 'title', 'subtitle', 'slashCommand', 'symbol', 'template', 'pinnedToWelcome', 'sortOrder'],
};

const parseJSONArray = (value) => {
  try {
    const parsed = JSON.parse(value || '[]');
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
};

/**
 * 本地 SQLite 存储。数据库位于 %APPDATA%/CornerTalk/chat.sqlite（Electron userData 目录），
 * 保留与 macOS 版一致的 initial_schema → v2_enhancements 迁移链与 FTS5 trigram 全文索引。
 */
class ChatStore {
  constructor(options = {}) {
    const dbPath = options.path || ChatStore.defaultPath(options.appDataDir);
    if (dbPath !== ':memory:') {
      fs.mkdirSync(path.dirname(dbPath), { recursive: true });
    }
    this.path = dbPath;
    this.db = new DatabaseSync(dbPath);
    this.statements = new Map();
    this.db.exec('PRAGMA foreign_keys = ON;');
    this.migrate();
    // 迁移期间的 DDL 会让已缓存语句失效，统一清掉再进入运行期。
    this.statements.clear();
    this.recoverInterrupted();
  }

  /**
   * 带缓存的 prepare：长时间运行时每次读写都新建语句会持续累积句柄与内存。
   * 同一 SQL 只准备一次，重复使用（node:sqlite 的语句可安全复用）。
   */
  prep(sql) {
    let statement = this.statements.get(sql);
    if (!statement) {
      statement = this.db.prepare(sql);
      this.statements.set(sql, statement);
    }
    return statement;
  }

  static defaultPath(appDataDir) {
    const base = appDataDir || process.env.CORNERTALK_DATA_DIR || path.join(process.cwd(), '.data');
    return path.join(base, 'chat.sqlite');
  }

  tx(fn) {
    this.db.exec('BEGIN IMMEDIATE;');
    try {
      const result = fn();
      this.db.exec('COMMIT;');
      return result;
    } catch (error) {
      try { this.db.exec('ROLLBACK;'); } catch { /* 忽略回滚失败 */ }
      throw error;
    }
  }

  hasMigration(name) {
    const row = this.prep('SELECT 1 AS ok FROM schema_migrations WHERE name = ?').get(name);
    return Boolean(row);
  }

  registerMigration(name, fn) {
    if (this.hasMigration(name)) return;
    this.tx(() => {
      fn();
      this.prep('INSERT INTO schema_migrations (name, appliedAt) VALUES (?, ?)').run(name, new Date().toISOString());
    });
  }

  migrate() {
    this.db.exec('CREATE TABLE IF NOT EXISTS schema_migrations (name TEXT PRIMARY KEY, appliedAt TEXT NOT NULL);');
    this.registerMigration('initial_schema', () => this.applyInitialSchema());
    this.registerMigration('v2_enhancements', () => this.applyV2Enhancements());
    this.registerMigration('v3_web_search', () => this.applyV3WebSearch());
    this.registerMigration('v4_web_search_default_on', () => this.applyV4WebSearchDefaultOn());
  }

  hasColumn(table, column) {
    return this.prep(`PRAGMA table_info(${table})`).all().some((row) => row.name === column);
  }

  addColumnIfMissing(table, column, definition) {
    if (this.hasColumn(table, column)) return;
    this.db.exec(`ALTER TABLE ${table} ADD COLUMN ${column} ${definition};`);
  }

  applyInitialSchema() {
    this.db.exec(`
      CREATE TABLE providers (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        name TEXT NOT NULL,
        baseURL TEXT NOT NULL,
        enabled BOOLEAN NOT NULL
      );
      CREATE TABLE models (
        id TEXT PRIMARY KEY,
        providerID TEXT NOT NULL REFERENCES providers(id) ON DELETE RESTRICT,
        name TEXT NOT NULL,
        modelID TEXT NOT NULL,
        enabled BOOLEAN NOT NULL,
        isDefault BOOLEAN NOT NULL,
        supportsThinking BOOLEAN NOT NULL
      );
      CREATE TABLE conversations (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        modelID TEXT NOT NULL REFERENCES models(id) ON DELETE RESTRICT,
        draft TEXT NOT NULL,
        createdAt DATETIME NOT NULL,
        updatedAt DATETIME NOT NULL
      );
      CREATE INDEX idx_conversations_updatedAt ON conversations(updatedAt);
      CREATE TABLE messages (
        id TEXT PRIMARY KEY,
        conversationID TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
        turnID TEXT NOT NULL,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        reasoning TEXT NOT NULL,
        status TEXT NOT NULL,
        providerID TEXT NOT NULL REFERENCES providers(id) ON DELETE RESTRICT,
        modelID TEXT NOT NULL REFERENCES models(id) ON DELETE RESTRICT,
        actualModel TEXT NOT NULL,
        createdAt DATETIME NOT NULL,
        error TEXT,
        finishReason TEXT,
        totalTokens INTEGER
      );
      CREATE INDEX idx_messages_conversationID ON messages(conversationID);
      CREATE INDEX idx_messages_turnID ON messages(turnID);
    `);
    const insertProvider = this.prep('INSERT INTO providers (id, kind, name, baseURL, enabled) VALUES (?, ?, ?, ?, ?)');
    for (const p of DEFAULT_PROVIDERS) insertProvider.run(p.id, p.kind, p.name, p.baseURL, bool(p.enabled));
    const insertModel = this.prep(
      'INSERT INTO models (id, providerID, name, modelID, enabled, isDefault, supportsThinking) VALUES (?, ?, ?, ?, ?, ?, ?)');
    for (const m of DEFAULT_MODELS) insertModel.run(m.id, m.providerID, m.name, m.modelID, bool(m.enabled), bool(m.isDefault), bool(m.supportsThinking));
  }

  applyV2Enhancements() {
    this.db.exec(`
      ALTER TABLE models ADD COLUMN supportsVision BOOLEAN NOT NULL DEFAULT 0;
      ALTER TABLE conversations ADD COLUMN isPinned BOOLEAN NOT NULL DEFAULT 0;
      ALTER TABLE conversations ADD COLUMN thinkingEnabled BOOLEAN NOT NULL DEFAULT 0;
      ALTER TABLE messages ADD COLUMN attachments TEXT NOT NULL DEFAULT '[]';
      CREATE TABLE prompts (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        subtitle TEXT NOT NULL,
        slashCommand TEXT NOT NULL UNIQUE,
        symbol TEXT NOT NULL,
        template TEXT NOT NULL,
        pinnedToWelcome BOOLEAN NOT NULL DEFAULT 0,
        sortOrder INTEGER NOT NULL DEFAULT 0
      );
    `);
    const insertPrompt = this.prep(`INSERT INTO prompts
      (id, title, subtitle, slashCommand, symbol, template, pinnedToWelcome, sortOrder) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`);
    for (const p of DEFAULT_PROMPTS) {
      insertPrompt.run(p.id, p.title, p.subtitle, p.slashCommand, p.symbol, p.template, bool(p.pinnedToWelcome), p.sortOrder);
    }
    this.db.exec(`
      CREATE VIRTUAL TABLE messages_fts USING fts5(
        messageID UNINDEXED,
        conversationID UNINDEXED,
        content,
        tokenize = 'trigram'
      );
      INSERT INTO messages_fts(messageID, conversationID, content)
        SELECT id, conversationID, content FROM messages WHERE role != 'divider' AND content != '';
      CREATE TRIGGER messages_fts_ai AFTER INSERT ON messages WHEN new.role != 'divider' BEGIN
        INSERT INTO messages_fts(messageID, conversationID, content) VALUES (new.id, new.conversationID, new.content);
      END;
      CREATE TRIGGER messages_fts_ad AFTER DELETE ON messages BEGIN
        DELETE FROM messages_fts WHERE messageID = old.id;
      END;
      CREATE TRIGGER messages_fts_au AFTER UPDATE OF content ON messages BEGIN
        DELETE FROM messages_fts WHERE messageID = old.id;
        INSERT INTO messages_fts(messageID, conversationID, content)
        SELECT new.id, new.conversationID, new.content WHERE new.role != 'divider';
      END;
    `);
  }

  /** v3：会话级联网搜索开关 + 助手消息的 DeepSeek 服务端工具块与引用（原样回传多轮上下文）。 */
  applyV3WebSearch() {
    this.addColumnIfMissing('conversations', 'webSearchEnabled', 'BOOLEAN NOT NULL DEFAULT 0');
    this.addColumnIfMissing('messages', 'serverToolCalls', "TEXT NOT NULL DEFAULT '[]'");
    this.addColumnIfMissing('messages', 'annotations', "TEXT NOT NULL DEFAULT '[]'");
  }

  /**
   * 联网搜索改为默认开启：此前版本把开关默认置为关，且不支持的模型看不到开关，
   * 导致「配好模型却永远不联网」。这里把已有会话的开关一并打开（界面上随时可关）。
   */
  applyV4WebSearchDefaultOn() {
    if (!this.hasColumn('conversations', 'webSearchEnabled')) return;
    this.db.exec('UPDATE conversations SET webSearchEnabled = 1;');
  }

  recoverInterrupted() {
    this.prep("UPDATE messages SET status = 'interrupted', error = ? WHERE status = 'generating'")
      .run('应用在回答完成前退出，可手动重试。');
  }

  close() {
    this.statements.clear();
    try { this.db.close(); } catch { /* 已关闭 */ }
  }

  // ---------- 行映射 ----------

  mapProvider(row) {
    return { id: row.id, kind: row.kind, name: row.name, baseURL: row.baseURL, enabled: Boolean(row.enabled) };
  }

  mapModel(row) {
    return {
      id: row.id, providerID: row.providerID, name: row.name, modelID: row.modelID,
      enabled: Boolean(row.enabled), isDefault: Boolean(row.isDefault),
      supportsThinking: Boolean(row.supportsThinking), supportsVision: Boolean(row.supportsVision),
    };
  }

  mapConversation(row) {
    return {
      id: row.id, title: row.title, modelID: row.modelID, draft: row.draft,
      createdAt: date(row.createdAt), updatedAt: date(row.updatedAt),
      isPinned: Boolean(row.isPinned), thinkingEnabled: Boolean(row.thinkingEnabled),
      webSearchEnabled: Boolean(row.webSearchEnabled),
    };
  }

  mapMessage(row) {
    const attachments = parseJSONArray(row.attachments);
    return {
      id: row.id, conversationID: row.conversationID, turnID: row.turnID, role: row.role,
      content: row.content, reasoning: row.reasoning, status: row.status,
      providerID: row.providerID, modelID: row.modelID, actualModel: row.actualModel,
      createdAt: date(row.createdAt), error: row.error ?? null, finishReason: row.finishReason ?? null,
      totalTokens: row.totalTokens == null ? null : Number(row.totalTokens),
      attachments,
      serverToolCalls: parseJSONArray(row.serverToolCalls),
      annotations: parseJSONArray(row.annotations),
    };
  }

  mapPrompt(row) {
    return {
      id: row.id, title: row.title, subtitle: row.subtitle, slashCommand: row.slashCommand,
      symbol: row.symbol, template: row.template,
      pinnedToWelcome: Boolean(row.pinnedToWelcome), sortOrder: Number(row.sortOrder),
    };
  }

  // ---------- 读取 ----------

  snapshot() {
    const conversations = this.prep('SELECT * FROM conversations ORDER BY isPinned DESC, updatedAt DESC')
      .all().map((row) => this.mapConversation(row));
    const providers = this.prep('SELECT * FROM providers ORDER BY id').all().map((row) => this.mapProvider(row));
    const models = this.prep('SELECT * FROM models ORDER BY name').all().map((row) => this.mapModel(row));
    const prompts = this.prep('SELECT * FROM prompts ORDER BY sortOrder, title').all().map((row) => this.mapPrompt(row));
    return { conversations, providers, models, prompts };
  }

  messages(conversationID) {
    return this.prep('SELECT * FROM messages WHERE conversationID = ? ORDER BY createdAt, rowid')
      .all(conversationID).map((row) => this.mapMessage(row));
  }

  // ---------- 会话与消息 ----------

  upsert(table, columns, values) {
    const placeholders = columns.map(() => '?').join(', ');
    const updates = columns.filter((c) => c !== 'id').map((c) => `${c} = excluded.${c}`).join(', ');
    this.prep(`INSERT INTO ${table} (${columns.join(', ')}) VALUES (${placeholders})
      ON CONFLICT(id) DO UPDATE SET ${updates}`).run(...values);
  }

  saveConversation(conversation) {
    const c = conversation;
    this.upsert('conversations', SCHEMA.conversations, [
      c.id, c.title, c.modelID, c.draft ?? '', iso(c.createdAt), iso(c.updatedAt), bool(c.isPinned), bool(c.thinkingEnabled),
      bool(c.webSearchEnabled),
    ]);
  }

  saveDraft(draft, conversationID) {
    this.prep('UPDATE conversations SET draft = ? WHERE id = ?').run(draft, conversationID);
  }

  saveMessage(message) {
    const m = message;
    this.upsert('messages', SCHEMA.messages, [
      m.id, m.conversationID, m.turnID, m.role, m.content ?? '', m.reasoning ?? '', m.status,
      m.providerID, m.modelID, m.actualModel, iso(m.createdAt), m.error ?? null, m.finishReason ?? null,
      m.totalTokens == null ? null : Number(m.totalTokens), JSON.stringify(m.attachments || []),
      JSON.stringify(Array.isArray(m.serverToolCalls) ? m.serverToolCalls : []),
      JSON.stringify(Array.isArray(m.annotations) ? m.annotations : []),
    ]);
  }

  /** 一轮问答落库：保存会话、可选插入用户消息、写入助手消息（同一事务）。 */
  beginTurn(conversation, user, assistant) {
    this.tx(() => {
      this.saveConversation(conversation);
      if (user) this.saveMessage(user);
      this.saveMessage(assistant);
    });
  }

  deleteConversation(id) {
    return this.tx(() => {
      const attachments = this.prep('SELECT attachments FROM messages WHERE conversationID = ?').all(id)
        .flatMap((row) => { try { return JSON.parse(row.attachments || '[]'); } catch { return []; } });
      this.prep('DELETE FROM conversations WHERE id = ?').run(id);
      return attachments;
    });
  }

  deleteMessage(id) {
    return this.tx(() => {
      const row = this.prep('SELECT attachments FROM messages WHERE id = ?').get(id);
      let attachments = [];
      if (row) { try { attachments = JSON.parse(row.attachments || '[]'); } catch { attachments = []; } }
      this.prep('DELETE FROM messages WHERE id = ?').run(id);
      return attachments;
    });
  }

  deleteTurn(conversationID, turnID) {
    return this.tx(() => {
      const rows = this.prep('SELECT id, attachments FROM messages WHERE conversationID = ? AND turnID = ?')
        .all(conversationID, turnID);
      const attachments = rows.flatMap((row) => { try { return JSON.parse(row.attachments || '[]'); } catch { return []; } });
      this.prep('DELETE FROM messages WHERE conversationID = ? AND turnID = ?').run(conversationID, turnID);
      return attachments;
    });
  }

  deleteMessagesAfter(conversationID, messageID, inclusive) {
    return this.tx(() => {
      const ordered = this.prep('SELECT id, attachments FROM messages WHERE conversationID = ? ORDER BY createdAt, rowid')
        .all(conversationID);
      const index = ordered.findIndex((row) => row.id === messageID);
      if (index < 0) return [];
      const start = inclusive ? index : index + 1;
      if (start >= ordered.length) return [];
      const doomed = ordered.slice(start);
      const remove = this.prep('DELETE FROM messages WHERE id = ?');
      for (const row of doomed) remove.run(row.id);
      return doomed.flatMap((row) => { try { return JSON.parse(row.attachments || '[]'); } catch { return []; } });
    });
  }

  /** 同时匹配标题与消息正文；查询长度 ≥ 3 走 FTS5 trigram，1–2 字符回退 LIKE。 */
  searchConversations(query) {
    const needle = String(query ?? '').trim();
    if (!needle) return [];
    const hits = new Map();
    const order = [];
    const lowerNeedle = needle.toLowerCase();
    const conversations = this.prep('SELECT id, title FROM conversations ORDER BY isPinned DESC, updatedAt DESC').all();
    for (const conv of conversations) {
      if (String(conv.title).toLowerCase().includes(lowerNeedle) || String(conv.title).toLocaleLowerCase().includes(lowerNeedle)) {
        hits.set(conv.id, null);
        order.push(conv.id);
      }
    }
    let rows;
    if (Array.from(needle).length >= 3) {
      const escaped = needle.replace(/"/g, '""');
      const ftsQuery = `"${escaped}"`;
      rows = this.prep('SELECT conversationID, content FROM messages_fts WHERE messages_fts MATCH ? ORDER BY rowid DESC')
        .all(ftsQuery);
    } else {
      const escapedLike = needle.replace(/\\/g, '\\\\').replace(/%/g, '\\%').replace(/_/g, '\\_');
      const like = `%${escapedLike}%`;
      rows = this.prep(`SELECT conversationID, content FROM messages
        WHERE role != 'divider' AND content LIKE ? ESCAPE '\\' ORDER BY createdAt DESC, rowid DESC`).all(like);
    }
    for (const row of rows) {
      if (row.conversationID == null || row.content == null) continue;
      const snippet = makeSnippet(row.content, needle);
      if (!hits.has(row.conversationID)) {
        order.push(row.conversationID);
        hits.set(row.conversationID, snippet);
      } else if (hits.get(row.conversationID) == null) {
        hits.set(row.conversationID, snippet);
      }
    }
    return order.map((id) => ({ conversationID: id, snippet: hits.get(id) ?? null }));
  }

  // ---------- 服务商 / 模型 / 指令 ----------

  saveProvider(provider) {
    this.upsert('providers', SCHEMA.providers, [provider.id, provider.kind, provider.name, provider.baseURL, bool(provider.enabled)]);
  }

  providerInUse(id) {
    const models = this.prep('SELECT COUNT(*) AS n FROM models WHERE providerID = ?').get(id).n;
    const messages = this.prep('SELECT COUNT(*) AS n FROM messages WHERE providerID = ?').get(id).n;
    return Number(models) > 0 || Number(messages) > 0;
  }

  deleteProvider(id) {
    return this.tx(() => {
      const row = this.prep('SELECT * FROM providers WHERE id = ?').get(id);
      if (!row || row.kind !== 'custom') return false;
      const models = Number(this.prep('SELECT COUNT(*) AS n FROM models WHERE providerID = ?').get(id).n);
      const messages = Number(this.prep('SELECT COUNT(*) AS n FROM messages WHERE providerID = ?').get(id).n);
      if (models > 0 || messages > 0) return false;
      const result = this.prep('DELETE FROM providers WHERE id = ?').run(id);
      return Number(result.changes) > 0;
    });
  }

  saveModel(model) {
    this.tx(() => {
      if (model.isDefault) this.db.exec('UPDATE models SET isDefault = 0');
      this.upsert('models', SCHEMA.models, [
        model.id, model.providerID, model.name, model.modelID, bool(model.enabled),
        bool(model.isDefault), bool(model.supportsThinking), bool(model.supportsVision),
      ]);
    });
  }

  /**
   * 删除模型。Windows 版允许删除任意模型：
   * 引用它的对话与消息会迁移到 fallback 模型（消息仍保留 actualModel 用于展示历史），
   * 若被删的是默认模型则由 fallback 接任默认；最后一个模型不允许删除。
   */
  deleteModel(id, fallbackID = null) {
    return this.tx(() => {
      const row = this.prep('SELECT * FROM models WHERE id = ?').get(id);
      if (!row) return { removed: false, reason: 'notFound' };
      const total = Number(this.prep('SELECT COUNT(*) AS n FROM models').get().n);
      if (total <= 1) return { removed: false, reason: 'last' };
      const fallback = fallbackID && fallbackID !== id
        ? this.prep('SELECT * FROM models WHERE id = ?').get(fallbackID)
        : null;
      if (!fallback) return { removed: false, reason: 'noFallback' };
      const movedConversations = Number(
        this.prep('UPDATE conversations SET modelID = ? WHERE modelID = ?').run(fallback.id, id).changes,
      );
      const movedMessages = Number(
        this.prep('UPDATE messages SET modelID = ?, providerID = ? WHERE modelID = ?')
          .run(fallback.id, fallback.providerID, id).changes,
      );
      if (row.isDefault) this.prep('UPDATE models SET isDefault = 1 WHERE id = ?').run(fallback.id);
      this.prep('DELETE FROM models WHERE id = ?').run(id);
      const currentDefault = this.prep('SELECT id FROM models WHERE isDefault = 1').get();
      if (!currentDefault) {
        const next = this.prep('SELECT id FROM models WHERE enabled = 1 ORDER BY rowid LIMIT 1').get()
          || this.prep('SELECT id FROM models ORDER BY rowid LIMIT 1').get();
        if (next) this.prep('UPDATE models SET isDefault = 1 WHERE id = ?').run(next.id);
      }
      return {
        removed: true, fallbackID: fallback.id, movedConversations, movedMessages,
      };
    });
  }

  savePrompt(prompt) {
    this.upsert('prompts', SCHEMA.prompts, [
      prompt.id, prompt.title, prompt.subtitle ?? '', prompt.slashCommand, prompt.symbol ?? 'sparkles',
      prompt.template, bool(prompt.pinnedToWelcome), Number(prompt.sortOrder) || 0,
    ]);
  }

  deletePrompt(id) {
    this.prep('DELETE FROM prompts WHERE id = ?').run(id);
  }

  resetDefaultPrompts() {
    this.tx(() => {
      this.db.exec('DELETE FROM prompts');
      const insertPrompt = this.prep(`INSERT INTO prompts
        (id, title, subtitle, slashCommand, symbol, template, pinnedToWelcome, sortOrder) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`);
      for (const p of DEFAULT_PROMPTS) {
        insertPrompt.run(p.id, p.title, p.subtitle, p.slashCommand, p.symbol, p.template, bool(p.pinnedToWelcome), p.sortOrder);
      }
    });
  }
}

module.exports = { ChatStore, makeSnippet };
