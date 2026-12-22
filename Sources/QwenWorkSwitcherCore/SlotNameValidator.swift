import Foundation

public enum SlotNameValidator {
    private static let maxLength = 64

    public static func validate(_ rawName: String) throws -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SwitcherError.invalidSlotName("名称不能为空")
        }
        guard trimmed.count <= maxLength else {
            throw SwitcherError.invalidSlotName("名称长度不能超过 \(maxLength) 个字符")
        }
        guard trimmed != SwitcherConstants.pendingNewSlotSentinel else {
            throw SwitcherError.invalidSlotName("该名称为系统保留标识")
        }
        guard trimmed != ".", trimmed != "..", !trimmed.hasPrefix(".") else {
            throw SwitcherError.invalidSlotName("名称不能以点号开头")
        }
        let forbiddenCharacters = CharacterSet(charactersIn: "/:\\\n\r\t\0")
        if trimmed.rangeOfCharacter(from: forbiddenCharacters) != nil {
            throw SwitcherError.invalidSlotName("名称不能包含 /、:、\\ 或换行等非法字符")
        }
        return trimmed
    }
}
