import Foundation
import LibreChatDomain

/// How long the model thought, measured here because the server does not save
/// it. Finished times go by the text itself: the saved reply that replaces the
/// live one has another ID but the same thoughts.
struct ThinkingTimes: Equatable {
    /// Shorter thoughts show no number.
    static let shortest = 2

    private(set) var startedAt: Date?
    private var part: Int?
    private var finished: [String: Int] = [:]

    func seconds(for text: String) -> Int? {
        finished[Self.key(text)].flatMap { $0 >= Self.shortest ? $0 : nil }
    }

    mutating func update(from old: [MessageContent], to new: [MessageContent], isFinal: Bool, now: Date = .now) {
        if let part, isFinal || part != new.count - 1 { finish(in: new, now: now) }
        guard !isFinal, startedAt == nil, case .reasoning? = new.last else { return }
        // A reply joined halfway was already thinking: its start is unknown.
        if old.indices.contains(new.count - 1), case .reasoning = old[new.count - 1] { return }
        startedAt = now
        part = new.count - 1
    }

    mutating func finish(in content: [MessageContent], now: Date = .now) {
        if let startedAt, let part, content.indices.contains(part), case let .reasoning(text) = content[part] {
            finished[Self.key(text)] = Int(now.timeIntervalSince(startedAt).rounded())
        }
        startedAt = nil
        part = nil
    }

    private static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
