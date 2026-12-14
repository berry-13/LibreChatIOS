import Foundation
import LibreChatDomain

/// A full skill as `GET /api/skills/:id` returns it.
public struct LibreChatSkillDTO: Decodable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var displayTitle: String?
    public var description: String
    public var body: String?
    public var frontmatter: [String: JSONValue]?
    public var category: String?
    public var disableModelInvocation: Bool?
    public var userInvocable: Bool?
    public var authorName: String?
    public var version: Int
    public var source: String?
    public var fileCount: Int?
    public var alwaysApply: Bool?

    private enum CodingKeys: String, CodingKey {
        case id = "_id"
        case name, displayTitle, description, body, frontmatter, category, disableModelInvocation
        case userInvocable, authorName, version, source, fileCount, alwaysApply
    }

    /// Skills synced from elsewhere (GitHub) are read-only on the server.
    public var isExternallyManaged: Bool { (source ?? "inline") != "inline" }
}

/// Who may start a skill: the agent on its own, only a person, or both.
public enum SkillInvocationMode: String, CaseIterable, Sendable {
    case both, auto, manual

    public init(disableModelInvocation: Bool?, userInvocable: Bool?) {
        if disableModelInvocation == true {
            self = .manual
        } else if userInvocable == false {
            self = .auto
        } else {
            self = .both
        }
    }
}

/// The web's skill form values, with its create and update payload rules.
public struct SkillDraft: Equatable, Sendable {
    public static let nameMaxLength = 64
    public static let descriptionMaxLength = 1024
    public static let defaultBody = """
    # Overview
    Describe what this skill does and how it should be applied.

    ## When to use
    - List concrete signals that should trigger this skill
    - Add examples that make the trigger unambiguous

    ## How to apply
    Walk through the steps the agent should take.

    """

    public var name: String
    public var description: String
    public var body: String
    public var category: String
    public var mode: SkillInvocationMode
    public var alwaysApply: Bool

    public init(
        name: String = "",
        description: String = "",
        body: String = SkillDraft.defaultBody,
        category: String = "",
        mode: SkillInvocationMode = .both,
        alwaysApply: Bool = false
    ) {
        self.name = name
        self.description = description
        self.body = body
        self.category = category
        self.mode = mode
        self.alwaysApply = alwaysApply
    }

    public init(skill: LibreChatSkillDTO) {
        self.init(
            name: skill.name,
            description: skill.description,
            body: skill.body ?? "",
            category: skill.category ?? "",
            mode: SkillInvocationMode(
                disableModelInvocation: skill.disableModelInvocation,
                userInvocable: skill.userInvocable
            ),
            alwaysApply: skill.alwaysApply == true
        )
    }

    /// The first problem with the form, in the web's words, or nil.
    public var validationMessage: String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Name is required" }
        if name.count > Self.nameMaxLength {
            return "Name must be \(Self.nameMaxLength) characters or fewer"
        }
        if name.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) == nil {
            return "Use lowercase letters, digits, and dashes only (kebab-case)"
        }
        if description.isEmpty { return "Description is required" }
        // The catalog mapper limits descriptions by UTF-16 length.
        if description.utf16.count > Self.descriptionMaxLength {
            return "Description must be \(Self.descriptionMaxLength) characters or fewer"
        }
        return nil
    }

    private static func modeFrontmatter(_ mode: SkillInvocationMode) -> [String: JSONValue] {
        [
            "user-invocable": .bool(mode != .auto),
            "disable-model-invocation": .bool(mode == .manual)
        ]
    }

    /// The web's `toPayload`: an update carries only what changed, so an
    /// edit to the name never rewrites a mode or flag the author left alone.
    public func payload(updating skill: LibreChatSkillDTO? = nil) -> [String: JSONValue] {
        let base = skill.map(SkillDraft.init(skill:)) ?? SkillDraft()
        let sendsBody = skill == nil || body != base.body
        var payload: [String: JSONValue] = [
            "name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)),
            "description": .string(description.trimmingCharacters(in: .whitespacesAndNewlines))
        ]
        if sendsBody { payload["body"] = .string(body) }
        // An emptied category is sent as "" so the stored one is cleared.
        if skill != nil, category != base.category {
            payload["category"] = .string(category)
        } else if !category.isEmpty {
            payload["category"] = .string(category)
        }
        if mode != base.mode {
            var frontmatter = skill?.frontmatter ?? [:]
            frontmatter.removeValue(forKey: "name")
            frontmatter.removeValue(forKey: "description")
            frontmatter.merge(Self.modeFrontmatter(mode)) { _, new in new }
            payload["frontmatter"] = .object(frontmatter)
        }
        // The server reads always-apply from a submitted body or frontmatter,
        // so the switch rides along with either to keep it as shown.
        if sendsBody || payload["frontmatter"] != nil || alwaysApply != base.alwaysApply {
            payload["alwaysApply"] = .bool(alwaysApply)
        }
        return payload
    }
}

public enum LibreChatSkillAuthoringAPI {
    public static func skill(id: SkillID) -> APIRequest<LibreChatSkillDTO> {
        APIRequest(
            path: "api/skills/\(id.rawValue)",
            pathComponents: ["api", "skills", id.rawValue],
            retryPolicy: .idempotent(maximumAttempts: 2)
        )
    }

    public static func create(_ draft: SkillDraft) throws -> APIRequest<LibreChatSkillDTO> {
        try APIRequest(path: "api/skills", body: JSONValue.object(draft.payload()))
    }

    public static func update(
        id: SkillID,
        expectedVersion: Int,
        payload: [String: JSONValue]
    ) throws -> APIRequest<LibreChatSkillDTO> {
        var body = payload
        body["expectedVersion"] = .number(Double(expectedVersion))
        return try APIRequest(
            method: .patch,
            path: "api/skills/\(id.rawValue)",
            pathComponents: ["api", "skills", id.rawValue],
            body: JSONValue.object(body)
        )
    }

    public static func delete(id: SkillID) -> APIRequest<EmptyResponse> {
        APIRequest(
            method: .delete,
            path: "api/skills/\(id.rawValue)",
            pathComponents: ["api", "skills", id.rawValue],
            retryPolicy: .never
        )
    }
}
