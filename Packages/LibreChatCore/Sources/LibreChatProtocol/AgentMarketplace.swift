import Foundation
import LibreChatDomain

/// One entry of `GET /api/agents/categories`.
public struct AgentCategoryDTO: Decodable, Equatable, Sendable {
    public var value: String
    public var label: String?
    public var count: Int?
}

public enum LibreChatAgentMarketplaceAPI {
    public static func categories() -> APIRequest<[AgentCategoryDTO]> {
        APIRequest(
            path: "api/agents/categories",
            pathComponents: ["api", "agents", "categories"],
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }

    /// English strings for the seeded categories, whose stored labels are web
    /// translation keys.
    static let seededLabels: [String: String] = [
        "com_agents_category_general": "General",
        "com_agents_category_hr": "Human Resources",
        "com_agents_category_rd": "Research & Development",
        "com_agents_category_finance": "Finance",
        "com_agents_category_it": "IT",
        "com_agents_category_sales": "Sales",
        "com_agents_category_aftersales": "After Sales"
    ]

    /// Mirrors the web tab labels: the two synthetic tabs get fixed names, a
    /// translation key resolves to its English string, and anything else shows
    /// the stored label or the capitalized value.
    public static func displayLabel(for dto: AgentCategoryDTO) -> String {
        switch dto.value {
        case AgentCategory.promoted: return "Top Picks"
        case AgentCategory.all: return "All"
        default: break
        }
        if let label = dto.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            if label.hasPrefix("com_") {
                if let english = seededLabels[label] { return english }
            } else {
                return label
            }
        }
        return dto.value.prefix(1).uppercased() + dto.value.dropFirst()
    }

    public static func categories(from dtos: [AgentCategoryDTO]) -> [AgentCategory] {
        var seen = Set<String>()
        return dtos.compactMap { dto in
            let value = dto.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, seen.insert(value).inserted else { return nil }
            return AgentCategory(value: value, label: displayLabel(for: dto), count: dto.count)
        }
    }
}
