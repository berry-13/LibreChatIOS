import LibreChatDomain
import SwiftUI

/// A stable, presentation-only index over an already-authorized target
/// catalog. It never changes server order or manufactures target choices.
struct ChatTargetPickerIndex: Equatable {
    enum Category: Int, CaseIterable, Identifiable, Sendable {
        case configured
        case agents
        case models

        var id: Self { self }

        var title: String {
            switch self {
            case .configured: "Configured"
            case .agents: "Agents"
            case .models: "Models"
            }
        }

        var systemImage: String {
            switch self {
            case .configured: "slider.horizontal.3"
            case .agents: "person.crop.circle"
            case .models: "sparkles"
            }
        }
    }

    struct Group: Equatable, Identifiable, Sendable {
        let category: Category
        let options: [ChatTargetOption]

        var id: Category { category }
    }

    let groups: [Group]

    init(options: [ChatTargetOption]) {
        var buckets: [Category: [ChatTargetOption]] = [:]
        for option in options {
            buckets[Self.category(for: option), default: []].append(option)
        }
        groups = Category.allCases.compactMap { category in
            guard let options = buckets[category], !options.isEmpty else { return nil }
            return Group(category: category, options: options)
        }
    }

    func matching(_ query: String) -> [Group] {
        let terms = query
            .split(whereSeparator: { $0.isWhitespace })
            .map {
                String($0).folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                )
            }
        guard !terms.isEmpty else { return groups }

        return groups.compactMap { group in
            let matches = group.options.filter { option in
                let searchable = [
                    option.label,
                    option.subtitle,
                    option.target.model,
                    option.target.endpoint,
                    option.target.spec
                ]
                .compactMap { $0 }
                .joined(separator: " ")
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                return terms.allSatisfy(searchable.contains)
            }
            guard !matches.isEmpty else { return nil }
            return Group(category: group.category, options: matches)
        }
    }

    private static func category(for option: ChatTargetOption) -> Category {
        if option.id.hasPrefix("spec:") || option.target.spec != nil { return .configured }
        if option.target.agentID != nil { return .agents }
        return .models
    }
}
