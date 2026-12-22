import Foundation

public struct ParsedSlotsMetadata: Equatable, Sendable {
    public let activeSlot: String?
    public let primarySlot: String?

    public init(activeSlot: String?, primarySlot: String?) {
        self.activeSlot = activeSlot
        self.primarySlot = primarySlot
    }
}

public enum SlotsMarkdownParser {
    /// 只读解析可选 slots.md 中的当前活跃槽位与主力账号槽位
    public static func parse(markdown: String) -> ParsedSlotsMetadata {
        let active = extractField(
            pattern: #"当前活跃槽位(?:\*\*)?\s*[：:]\s*`?([^`\s（(\n]+)`?"#,
            in: markdown
        )
        let primary = extractField(
            pattern: #"主力账号槽位(?:\*\*)?\s*[：:]\s*`?([^`\s（(\n]+)`?"#,
            in: markdown
        )
        return ParsedSlotsMetadata(activeSlot: active, primarySlot: primary)
    }

    public static func parseFile(at url: URL) -> ParsedSlotsMetadata? {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        let parsed = parse(markdown: content)
        if parsed.activeSlot == nil && parsed.primarySlot == nil {
            return nil
        }
        return parsed
    }

    /// 从无障碍树文本中提取欢迎语“好，XXXX”中的 4 位尾号（例如“下午好，1234” -> “1234”）
    public static func extractSuggestedSlotName(from texts: [String]) -> String? {
        let digitPattern = #"好[，,]\s*([0-9]{4})(?:\b|[^0-9]|$)"#
        for text in texts {
            if let match = extractField(pattern: digitPattern, in: text) {
                return match
            }
        }
        let fallbackPattern = #"好[，,]\s*([^\s，,。！!？?\n]{1,16})"#
        for text in texts {
            if let candidate = extractField(pattern: fallbackPattern, in: text),
               (try? SlotNameValidator.validate(candidate)) != nil {
                return candidate
            }
        }
        return nil
    }

    private static func extractField(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let value = String(text[captureRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
