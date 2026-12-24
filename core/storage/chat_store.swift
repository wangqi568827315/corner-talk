import Foundation
import GRDB

actor ChatStore {
    private let database: DatabaseQueue

    init(path: String? = nil) throws {
        if let path {
            database = try DatabaseQueue(path: path)
        } else {
            let folder = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("CornerTalk")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            database = try DatabaseQueue(path: folder.appendingPathComponent("chat.sqlite").path)
        }
        var migrator = DatabaseMigrator()
        migrator.registerMigration("initial_schema") { db in
            try db.create(table: "providers") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("name", .text).notNull()
                t.column("baseURL", .text).notNull()
                t.column("enabled", .boolean).notNull()
            }
            try db.create(table: "models") { t in
                t.primaryKey("id", .text)
                t.column("providerID", .text).notNull().references("providers", onDelete: .restrict)
                t.column("name", .text).notNull()
                t.column("modelID", .text).notNull()
                t.column("enabled", .boolean).notNull()
                t.column("isDefault", .boolean).notNull()
                t.column("supportsThinking", .boolean).notNull()
            }
            try db.create(table: "conversations") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("modelID", .text).notNull().references("models", onDelete: .restrict)
                t.column("draft", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull().indexed()
            }
            try db.create(table: "messages") { t in
                t.primaryKey("id", .text)
                t.column("conversationID", .text).notNull().references("conversations", onDelete: .cascade).indexed()
                t.column("turnID", .text).notNull().indexed()
                t.column("role", .text).notNull()
                t.column("content", .text).notNull()
                t.column("reasoning", .text).notNull()
                t.column("status", .text).notNull()
                t.column("providerID", .text).notNull().references("providers", onDelete: .restrict)
                t.column("modelID", .text).notNull().references("models", onDelete: .restrict)
                t.column("actualModel", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("error", .text)
                t.column("finishReason", .text)
                t.column("totalTokens", .integer)
            }
            try db.execute(sql: """
                INSERT INTO providers (id, kind, name, baseURL, enabled) VALUES
                ('deepseek', 'deepSeek', 'DeepSeek', 'https://api.deepseek.com', 1),
                ('doubao', 'doubao', '豆包 · 火山方舟', 'https://ark.cn-beijing.volces.com/api/v3', 1)
                """)
            try db.execute(sql: """
                INSERT INTO models (id, providerID, name, modelID, enabled, isDefault, supportsThinking) VALUES
                ('deepseek-flash', 'deepseek', 'DeepSeek Flash', 'deepseek-flash', 1, 1, 1),
                ('deepseek-pro', 'deepseek', 'DeepSeek V4 Pro', 'deepseek-v4-pro', 1, 0, 1)
                """)
        }
        migrator.registerMigration("v2_enhancements") { db in
            try db.alter(table: "models") { t in
                t.add(column: "supportsVision", .boolean).notNull().defaults(to: false)
            }
            try db.alter(table: "conversations") { t in
                t.add(column: "isPinned", .boolean).notNull().defaults(to: false)
                t.add(column: "thinkingEnabled", .boolean).notNull().defaults(to: false)
            }
            try db.alter(table: "messages") { t in
                t.add(column: "attachments", .text).notNull().defaults(to: "[]")
            }
            try db.create(table: "prompts") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("subtitle", .text).notNull()
                t.column("slashCommand", .text).notNull().unique()
                t.column("symbol", .text).notNull()
                t.column("template", .text).notNull()
                t.column("pinnedToWelcome", .boolean).notNull().defaults(to: false)
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
            }
            for preset in PromptTemplate.defaults { try preset.insert(db) }
            try db.execute(sql: """
                CREATE VIRTUAL TABLE messages_fts USING fts5(
                    messageID UNINDEXED,
                    conversationID UNINDEXED,
                    content,
                    tokenize = 'trigram'
                )
                """)
            try db.execute(sql: """
                INSERT INTO messages_fts(messageID, conversationID, content)
                SELECT id, conversationID, content FROM messages WHERE role != 'divider' AND content != ''
                """)
            try db.execute(sql: """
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
                """)
        }
        migrator.registerMigration("v3_web_search") { db in
            try db.alter(table: "models") { t in
                t.add(column: "supportsTools", .boolean).notNull().defaults(to: true)
            }
            try db.alter(table: "conversations") { t in
                t.add(column: "webSearchEnabled", .boolean).notNull().defaults(to: false)
            }
            try db.alter(table: "messages") { t in
                t.add(column: "sources", .text).notNull().defaults(to: "[]")
                t.add(column: "searchQueries", .text).notNull().defaults(to: "[]")
            }
        }
        migrator.registerMigration("v4_native_search") { db in
            try db.alter(table: "models") { t in
                t.add(column: "supportsNativeSearch", .boolean).notNull().defaults(to: false)
            }
        }
        try migrator.migrate(database)
        try database.write { db in
            try db.execute(sql: "UPDATE messages SET status = 'interrupted', error = ? WHERE status = 'generating'",
                           arguments: ["应用在回答完成前退出，可手动重试。"])
        }
    }

    func snapshot() throws -> StoreSnapshot {
        try database.read { db in
            StoreSnapshot(
                conversations: try ConversationRecord.order(Column("isPinned").desc, Column("updatedAt").desc).fetchAll(db),
                providers: try ProviderRecord.order(Column("id")).fetchAll(db),
                models: try ModelRecord.order(Column("name")).fetchAll(db),
                prompts: try PromptTemplate.order(Column("sortOrder"), Column("title")).fetchAll(db))
        }
    }

    func messages(for id: String) throws -> [MessageRecord] {
        try database.read { db in
            try MessageRecord.filter(Column("conversationID") == id).order(Column("createdAt"), Column("rowid")).fetchAll(db)
        }
    }

    func saveConversation(_ conversation: ConversationRecord) throws {
        try database.write { db in try conversation.save(db) }
    }

    func saveDraft(_ draft: String, for id: String) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE conversations SET draft = ? WHERE id = ?", arguments: [draft, id])
        }
    }

    func saveMessage(_ message: MessageRecord) throws {
        try database.write { db in try message.save(db) }
    }

    func beginTurn(conversation: ConversationRecord, user: MessageRecord?, assistant: MessageRecord) throws {
        try database.write { db in
            try conversation.save(db)
            if let user { try user.insert(db) }
            try assistant.save(db)
        }
    }

    @discardableResult
    func deleteConversation(_ id: String) throws -> [MessageAttachment] {
        try database.write { db in
            let existing = try MessageRecord.filter(Column("conversationID") == id).fetchAll(db)
            let attachments = existing.flatMap(\.attachments)
            _ = try ConversationRecord.deleteOne(db, key: id)
            return attachments
        }
    }

    @discardableResult
    func deleteMessage(_ id: String) throws -> [MessageAttachment] {
        try database.write { db in
            let attachments = try MessageRecord.fetchOne(db, key: id)?.attachments ?? []
            _ = try MessageRecord.deleteOne(db, key: id)
            return attachments
        }
    }

    @discardableResult
    func deleteTurn(conversationID: String, turnID: String) throws -> [MessageAttachment] {
        try database.write { db in
            let items = try MessageRecord
                .filter(Column("conversationID") == conversationID && Column("turnID") == turnID)
                .fetchAll(db)
            let attachments = items.flatMap(\.attachments)
            try MessageRecord
                .filter(Column("conversationID") == conversationID && Column("turnID") == turnID)
                .deleteAll(db)
            return attachments
        }
    }

    @discardableResult
    func deleteMessagesAfter(conversationID: String, messageID: String, inclusive: Bool) throws -> [MessageAttachment] {
        try database.write { db in
            let ordered = try MessageRecord
                .filter(Column("conversationID") == conversationID)
                .order(Column("createdAt"), Column("rowid"))
                .fetchAll(db)
            guard let index = ordered.firstIndex(where: { $0.id == messageID }) else { return [] }
            let start = inclusive ? index : index + 1
            guard start < ordered.count else { return [] }
            let doomed = Array(ordered[start...])
            let ids = doomed.map(\.id)
            try MessageRecord.filter(ids.contains(Column("id"))).deleteAll(db)
            return doomed.flatMap(\.attachments)
        }
    }

    func searchConversations(query: String) throws -> [ConversationSearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        return try database.read { db in
            var hitsByID: [String: String?] = [:]
            var order: [String] = []
            let titleRows = try ConversationRecord
                .order(Column("isPinned").desc, Column("updatedAt").desc)
                .fetchAll(db)
            for conv in titleRows where conv.title.localizedCaseInsensitiveContains(needle) {
                hitsByID[conv.id] = nil
                order.append(conv.id)
            }
            let matchedMessages: [(conversationID: String, content: String)]
            if needle.count >= 3 {
                let escaped = needle.replacingOccurrences(of: "\"", with: "\"\"")
                let ftsQuery = "\"\(escaped)\""
                let rows = try Row.fetchAll(db, sql: """
                    SELECT conversationID, content FROM messages_fts
                    WHERE messages_fts MATCH ?
                    ORDER BY rowid DESC
                    """, arguments: [ftsQuery])
                matchedMessages = rows.compactMap { row in
                    guard let cid: String = row["conversationID"], let content: String = row["content"] else { return nil }
                    return (cid, content)
                }
            } else {
                let like = "%\(needle.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_"))%"
                let rows = try Row.fetchAll(db, sql: """
                    SELECT conversationID, content FROM messages
                    WHERE role != 'divider' AND content LIKE ? ESCAPE '\\'
                    ORDER BY createdAt DESC, rowid DESC
                    """, arguments: [like])
                matchedMessages = rows.compactMap { row in
                    guard let cid: String = row["conversationID"], let content: String = row["content"] else { return nil }
                    return (cid, content)
                }
            }
            for item in matchedMessages {
                let snippet = Self.makeSnippet(content: item.content, needle: needle)
                if hitsByID[item.conversationID] == nil {
                    if !order.contains(item.conversationID) { order.append(item.conversationID) }
                    hitsByID[item.conversationID] = snippet
                } else if hitsByID[item.conversationID] ?? nil == nil {
                    hitsByID[item.conversationID] = snippet
                }
            }
            return order.map { ConversationSearchHit(conversationID: $0, snippet: hitsByID[$0] ?? nil) }
        }
    }

    private static func makeSnippet(content: String, needle: String) -> String {
        let singleLine = content.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        guard let range = singleLine.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return String(singleLine.prefix(48))
        }
        let start = singleLine.index(range.lowerBound, offsetBy: -14, limitedBy: singleLine.startIndex) ?? singleLine.startIndex
        let end = singleLine.index(range.upperBound, offsetBy: 28, limitedBy: singleLine.endIndex) ?? singleLine.endIndex
        let prefix = start > singleLine.startIndex ? "…" : ""
        let suffix = end < singleLine.endIndex ? "…" : ""
        return prefix + singleLine[start..<end] + suffix
    }

    func saveProvider(_ provider: ProviderRecord) throws {
        try database.write { db in try provider.save(db) }
    }

    func providerInUse(_ id: String) throws -> Bool {
        try database.read { db in
            let modelCount = try ModelRecord.filter(Column("providerID") == id).fetchCount(db)
            let messageCount = try MessageRecord.filter(Column("providerID") == id).fetchCount(db)
            return modelCount > 0 || messageCount > 0
        }
    }

    @discardableResult
    func deleteProvider(_ id: String) throws -> Bool {
        try database.write { db in
            guard let provider = try ProviderRecord.fetchOne(db, key: id), !provider.kind.isBuiltIn else { return false }
            let modelCount = try ModelRecord.filter(Column("providerID") == id).fetchCount(db)
            let messageCount = try MessageRecord.filter(Column("providerID") == id).fetchCount(db)
            guard modelCount == 0 && messageCount == 0 else { return false }
            return try ProviderRecord.deleteOne(db, key: id)
        }
    }

    func saveModel(_ model: ModelRecord) throws {
        try database.write { db in
            if model.isDefault { try db.execute(sql: "UPDATE models SET isDefault = 0") }
            try model.save(db)
        }
    }

    func savePrompt(_ prompt: PromptTemplate) throws {
        try database.write { db in try prompt.save(db) }
    }

    func deletePrompt(_ id: String) throws {
        try database.write { db in _ = try PromptTemplate.deleteOne(db, key: id) }
    }

    func resetDefaultPrompts() throws {
        try database.write { db in
            try PromptTemplate.deleteAll(db)
            for preset in PromptTemplate.defaults { try preset.insert(db) }
        }
    }
}
