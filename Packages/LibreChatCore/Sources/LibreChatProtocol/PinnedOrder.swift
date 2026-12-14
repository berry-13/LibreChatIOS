import Foundation
import LibreChatDomain

/// `GET`/`POST /api/user/settings/pinned-order`: one ordering shared by the
/// sidebar's pinned favorites and pinned chats, as keys (`agent:`, `spec:`,
/// `model:`, `convo:`). Membership stays with each system; this only orders.
public enum LibreChatPinnedOrderAPI {
    public static func get() -> APIRequest<[String]> {
        APIRequest(
            path: "api/user/settings/pinned-order",
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }

    /// Whole-list replacement; the server echoes what it stored.
    public static func update(_ keys: [String]) throws -> APIRequest<[String]> {
        try APIRequest(
            method: .post,
            path: "api/user/settings/pinned-order",
            body: PinnedOrderBodyDTO(pinnedOrder: keys),
            retryPolicy: .never
        )
    }

    /// The web's `favoriteEntryKey`. The endpoint is length prefixed (in
    /// UTF-16 units, as JavaScript counts) so the encoding stays injective.
    public static func key(for favorite: ChatFavorite) -> String {
        switch favorite {
        case let .agent(id): "agent:\(id)"
        case let .spec(name): "spec:\(name)"
        case let .model(endpoint, model): "model:\(endpoint.utf16.count):\(endpoint):\(model)"
        }
    }

    public static func key(for conversationID: ConversationID) -> String {
        "convo:\(conversationID.rawValue)"
    }

    /// The order to store after reordering some displayed keys. Keys the
    /// screen does not show (chats in project folders, chats past the loaded
    /// pages) keep their stored positions; displayed keys the order lacks
    /// are added in display order first, then the reordered keys take the
    /// slots their old arrangement held.
    public static func merging(_ reordered: [String], into stored: [String], displayed: [String]) -> [String] {
        var base = stored
        var known = Set(stored)
        for key in displayed where known.insert(key).inserted {
            base.append(key)
        }
        let moving = Set(reordered)
        var next = reordered.makeIterator()
        return base.map { key in moving.contains(key) ? (next.next() ?? key) : key }
    }

    /// Stored keys order the items they still name; the rest follow in
    /// their natural order, so a stale order never hides an item.
    public static func ordered<Item>(_ items: [Item], by stored: [String], key: (Item) -> String) -> [Item] {
        guard !stored.isEmpty else { return items }
        let rank = Dictionary(stored.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let ranked = items
            .compactMap { item in rank[key(item)].map { (position: $0, item: item) } }
            .sorted { $0.position < $1.position }
            .map(\.item)
        let rest = items.filter { rank[key($0)] == nil }
        return ranked + rest
    }
}

private struct PinnedOrderBodyDTO: Encodable, Sendable {
    let pinnedOrder: [String]
}
