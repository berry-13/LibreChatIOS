import Foundation

/// The marketplace orderings `GET /api/agents?sort=` accepts.
public enum AgentSortOption: String, CaseIterable, Codable, Sendable {
    case newest
    case oldest
    case popular
    case author

    public var label: String {
        switch self {
        case .newest: "Newest first"
        case .oldest: "Oldest first"
        case .popular: "Popular"
        case .author: "By creator name"
        }
    }
}

/// One tab of the agent marketplace, as `GET /api/agents/categories` lists it.
/// `promoted` and `all` are the server's synthetic entries.
public struct AgentCategory: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let promoted = "promoted"
    public static let all = "all"

    public var value: String
    public var label: String
    public var count: Int?

    public var id: String { value }

    public init(value: String, label: String, count: Int? = nil) {
        self.value = value
        self.label = label
        self.count = count
    }
}

/// What the marketplace grid asks the list route for. A search keeps a real
/// category but drops the `promoted` and `all` pseudo-categories, as the web does.
public struct AgentDirectoryFilter: Equatable, Sendable {
    public var category: String
    public var sort: AgentSortOption
    public var mineOnly: Bool

    public init(category: String = AgentCategory.all, sort: AgentSortOption = .newest, mineOnly: Bool = false) {
        self.category = category
        self.sort = sort
        self.mineOnly = mineOnly
    }
}
