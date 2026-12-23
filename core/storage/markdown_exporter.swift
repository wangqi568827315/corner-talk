import Foundation

enum MarkdownExporter {
    static func export(conversation: ConversationRecord, messages: [MessageRecord],
                       includeReasoning: Bool = true) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var lines: [String] = []
        lines.append("# \(conversation.title)")
        lines.append("")
        lines.append("- 更新时间：\(formatter.string(from: conversation.updatedAt))")
        lines.append("- 导出自：CornerTalk")
        lines.append("")
        for message in messages {
            switch message.role {
            case .divider:
                lines.append("---")
                lines.append("*已开启新上下文*")
                lines.append("")
            case .user:
                lines.append("## 你")
                lines.append("")
                if !message.attachments.isEmpty {
                    let labels = message.attachments.map { "![\($0.filename)](\($0.filename))" }.joined(separator: " ")
                    lines.append(labels)
                    lines.append("")
                }
                if !message.content.isEmpty {
                    lines.append(message.content)
                    lines.append("")
                }
            case .assistant:
                lines.append("## CornerTalk (`\(message.actualModel)`)")
                lines.append("")
                if includeReasoning && !message.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append("<details>")
                    lines.append("<summary>深度思考</summary>")
                    lines.append("")
                    lines.append(message.reasoning)
                    lines.append("")
                    lines.append("</details>")
                    lines.append("")
                }
                if !message.content.isEmpty {
                    lines.append(message.content)
                    lines.append("")
                }
                if !message.sources.isEmpty {
                    lines.append("<details>")
                    lines.append("<summary>参考来源（\(message.sources.count)）</summary>")
                    lines.append("")
                    for (index, source) in message.sources.enumerated() {
                        lines.append("\(index + 1). [\(source.title)](\(source.url))")
                    }
                    lines.append("")
                    lines.append("</details>")
                    lines.append("")
                }
                if message.status != .complete {
                    lines.append("> 状态：\(message.status.title)")
                    lines.append("")
                }
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }
}
