import LibreChatDomain
import SwiftUI

struct PresetCreationDraft: Equatable {
    static let maximumTitleUTF16Length = 200
    static let maximumPromptPrefixUTF16Length = 32_000

    var title = ""
    var promptPrefix = ""

    var normalizedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedPromptPrefix: String? {
        promptPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil
            : promptPrefix
    }

    var canSave: Bool { validationMessage == nil }

    var validationMessage: String? {
        if normalizedTitle.isEmpty {
            return "Enter a preset name."
        }
        if normalizedTitle.utf16.count > Self.maximumTitleUTF16Length {
            return "Preset names can contain at most 200 characters."
        }
        if normalizedTitle.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            return "Preset names cannot contain line breaks or control characters."
        }
        if let normalizedPromptPrefix,
           normalizedPromptPrefix.utf16.count > Self.maximumPromptPrefixUTF16Length {
            return "The instructions are too long for a preset. Shorten them."
        }
        if let normalizedPromptPrefix,
           normalizedPromptPrefix.unicodeScalars.contains(where: { $0.value == 0 }) {
            return "Instructions contain an unsupported control character."
        }
        return nil
    }
}
