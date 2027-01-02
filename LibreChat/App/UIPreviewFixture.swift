#if DEBUG
import Foundation
import LibreChatDomain
import LibreChatProtocol
import QuartzCore
import SwiftUI
import UIKit

/// A small in-process chat server for owner previews (`-ui-preview`). It
/// speaks the resumable generation protocol with timed events, so a reply can
/// be watched arriving without a network, an account, or a model provider.
/// `PREVIEW_STATE` selects the unhappy paths.
final class UIPreviewServer: @unchecked Sendable {
    static let current: UIPreviewServer? = ProcessInfo.processInfo.arguments.contains("-ui-preview")
        ? UIPreviewServer(state: ProcessInfo.processInfo.environment["PREVIEW_STATE"] ?? "ready")
        : nil

    struct Frame {
        let delay: TimeInterval
        let data: Data
    }

    private struct Turn {
        let conversationID: String
        let userMessageID: String
        let responseID: String
        let createdAt: Int64
        let prompt: String
        var delivered = ""
        var isActive = true
        var isStopped = false
    }

    private let lock = NSLock()
    private let state: String
    private var conversations: [[String: Any]]
    private var messages: [String: [[String: Any]]]
    private var turns: [String: Turn] = [:]
    private var uploads = 0
    private var reads = 0
    /// In the state "lost" the network goes away with the first search.
    private var isDown = false

    private init(state: String) {
        self.state = state
        conversations = Self.savedTitles.enumerated().map { index, title in
            Self.conversation(id: "preview-\(index)", title: title, date: "2026-12-2\(3 - index / 3)T09:0\(index):00.000Z")
        }
        messages = [
            "preview-0": Self.history(conversationID: "preview-0", turns: Self.savedTurns),
            "preview-1": Self.history(
                conversationID: "preview-1", turns: Self.longChatTurns + (state == "short-end" ? Self.shortTurns : [])
            ),
            "preview-2": Self.practiceHistory,
            "preview-4": Self.pictureHistory,
            "preview-old-1": Self.history(conversationID: "preview-old-1", turns: Self.trainTurns, day: "2026-11-05"),
            "preview-old-2": Self.springHistory
        ]
        if state == "wide" {
            messages["preview-0"] = Self.history(conversationID: "preview-0", turns: [
                ("How should we get there?", String(repeating: "Take the train from the airport and walk from the station. ", count: 4)),
                ("Compare costs for two", """
                | Item | Per day | Days | Total | Notes |
                | :--- | ---: | ---: | ---: | :--- |
                | Hotel | €110 | 3 | €330 | Breakfast included, city tax is paid on arrival |
                | Food | €70 | 3 | €210 | One long lunch and a light dinner |

                ```python
                budget = {"hotel": 330, "food": 210, "transport": 42, "museums": 40}
                print(sum(budget.values()))
                ```
                """)
            ])
        }
        if state == "quotes" {
            var rows = Self.history(conversationID: "preview-0", turns: [
                ("When is the museum open?", "Every day except Monday, from 10 to 6."),
                ("Can we do both on Friday?", "Yes. Visit the market first and walk over to the museum after lunch.")
            ])
            rows[2]["quotes"] = PreviewScreens.quotes
            messages["preview-0"] = rows
        }
        if ProcessInfo.processInfo.environment["PREVIEW_WINDOWS"] == "2" {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(6))
                UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(role: .windowApplication))
            }
        }
        if let path = ProcessInfo.processInfo.environment["PREVIEW_METER"] {
            Task { @MainActor in PreviewFrameMeter.shared.start(path: path) }
        }
        if ProcessInfo.processInfo.environment["PREVIEW_ELSEWHERE"] == "1" {
            Task { @MainActor in
                _ = NotificationCenter.default.addObserver(
                    forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
                ) { [weak self] _ in self?.writeElsewhere() }
            }
        }
    }

    /// What the person did on their computer while the app was away.
    private func writeElsewhere() {
        lock.withLock {
            guard !conversations.contains(where: { $0["conversationId"] as? String == "preview-elsewhere" }) else { return }
            conversations.insert(Self.conversation(
                id: "preview-elsewhere", title: "Packing list for Saturday", date: "2026-12-24T09:00:00.000Z"
            ), at: 0)
            var rows = messages["preview-0"] ?? []
            var more = Self.history(conversationID: "preview-away", turns: [
                ("And if I am away for a week?", "Put the starter in the fridge. Feed it once before you leave and once when you are back.")
            ], day: "2026-12-24")
            for index in more.indices { more[index]["conversationId"] = "preview-0" }
            more[0]["parentMessageId"] = rows.last?["messageId"]
            rows += more
            messages["preview-0"] = rows
        }
    }

    // MARK: - JSON routes

    /// Nil leaves the route to the shared UI test fixture.
    func response(for request: URLRequest) -> (status: Int, body: Any)? {
        let path = request.url?.path ?? ""
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let fullSettings = ProcessInfo.processInfo.environment["PREVIEW_SETTINGS_FULL"] == "1"
        return lock.withLock { () -> (status: Int, body: Any)? in
            switch path {
            case "/api/config":
                if fullSettings {
                    return (200, [
                        "appTitle": "LibreChat",
                        "emailLoginEnabled": true,
                        "balance": ["enabled": true, "startBalance": 10_000] as [String: Any],
                        "memories": ["disabled": false] as [String: Any],
                        "mcpServers": ["demo": ["type": "stdio"]] as [String: Any],
                        "projects": ["enabled": true] as [String: Any],
                        "agentEventsEnabled": true,
                        "insightsEnabled": true,
                        "endpoints": [
                            "openAI": ["type": "openAI", "name": "OpenAI"],
                            "anthropic": ["type": "anthropic", "name": "Anthropic"],
                            "agents": ["type": "agents", "name": "Agents"]
                        ] as [String: Any],
                        "interface": [
                            "modelSelect": true, "presets": true, "parameters": true,
                            "temporaryChat": true, "temporaryChatRetention": 24,
                            "schedules": true, "memories": true, "mcpServers": true
                        ] as [String: Any]
                    ] as [String: Any])
                }
                return (200, [
                    "appTitle": "LibreChat",
                    "emailLoginEnabled": true,
                    "interface": ["modelSelect": true, "presets": true, "parameters": true,
                                  "temporaryChat": true, "temporaryChatRetention": 24] as [String: Any]
                ] as [String: Any])
            case "/api/roles/ADMIN", "/api/roles/USER" where fullSettings:
                let role = path.hasSuffix("/ADMIN") ? "ADMIN" : "USER"
                return (200, [
                    "name": role,
                    "permissions": [
                        "BOOKMARKS": ["USE": true],
                        "MEMORIES": ["USE": true, "READ": true, "CREATE": true, "UPDATE": true],
                        "AGENTS": ["USE": true, "CREATE": true],
                        "MCP_SERVERS": ["USE": true],
                        "SKILLS": ["USE": true, "CREATE": true],
                        "PROJECTS": ["USE": true, "CREATE": true],
                        "SCHEDULES": ["USE": true, "CREATE": true],
                        "AGENT_EVENTS": ["USE": true, "CREATE": true],
                        "REMOTE_AGENTS": ["USE": true],
                        "TEMPORARY_CHAT": ["USE": true]
                    ] as [String: Any]
                ] as [String: Any])
            case "/api/agents/events/setup/access" where fullSettings:
                return (200, ["read": true, "manage": true])
            case "/api/auth/refresh" where ProcessInfo.processInfo.environment["PREVIEW_USER_EMAIL"] != nil
                || ProcessInfo.processInfo.environment["PREVIEW_USER_ROLE"] != nil:
                let env = ProcessInfo.processInfo.environment
                var user: [String: Any] = [
                    "_id": "ui-test-account",
                    "name": "Alex",
                    "role": env["PREVIEW_USER_ROLE"] ?? "USER"
                ]
                if let email = env["PREVIEW_USER_EMAIL"] { user["email"] = email }
                return (200, ["token": "ui-test-token", "user": user] as [String: Any])
            case "/api/endpoints":
                if state == "no-models" { return (200, [String: String]()) }
                if fullSettings {
                    return (200, ["openAI": ["type": "openAI", "name": "OpenAI"],
                                  "anthropic": ["type": "anthropic", "name": "Anthropic"],
                                  "agents": ["type": "agents", "name": "Agents", "capabilities": ["skills"]] as [String: Any]] as [String: Any])
                }
                return (200, ["openAI": ["type": "openAI", "name": "OpenAI"],
                              "anthropic": ["type": "anthropic", "name": "Anthropic"]])
            case "/api/models":
                if state == "no-models" { return (200, [String: String]()) }
                return (200, ["openAI": ["gpt-5.2", "gpt-5-mini"], "anthropic": ["claude-sonnet-4-5"]])
            case "/api/auth/logout":
                return (200, [String: String]())
            case "/api/auth/login" where state == "two-factor":
                return (200, ["code": "TWO_FACTOR_ENROLLMENT_REQUIRED", "twoFASetupRequired": true, "tempToken": "sample"] as [String: Any])
            case "/api/auth/2fa/setup":
                return (200, ["otpauthUrl": "otpauth://totp/LibreChat:sample?secret=JBSWY3DPEHPK3PXP&issuer=LibreChat",
                              "backupCodes": [String]()] as [String: Any])
            case "/api/auth/2fa/setup/confirm":
                return (200, ["backupCodes": ["7k2m94qx", "p3vd81hc", "w9rt56zb", "n4jf27ly", "c8sg03ue", "x1ab75mo"],
                              "acknowledgementToken": "sample"] as [String: Any])
            case "/api/banner":
                guard ProcessInfo.processInfo.environment["PREVIEW_BANNER"] == "1" else { return nil }
                return (200, ["bannerId": "b1", "persistable": true,
                              "message": "Dr. Moreau's group: the results of the night shift are in the shared chat."] as [String: Any])
            case "/api/presets":
                return (200, [String]())
            case "/api/agents":
                return (200, ["data": [String](), "has_more": false] as [String: Any])
            case "/api/convos" where request.httpMethod == "DELETE":
                let id = (body["arg"] as? [String: Any])?["conversationId"] as? String
                conversations.removeAll { $0["conversationId"] as? String == id }
                return (201, ["acknowledged": true, "deletedCount": 1] as [String: Any])
            case "/api/convos":
                if let words = Self.searched(request) { return (200, ["conversations": found(words), "nextCursor": NSNull()] as [String: Any]) }
                if state == "list-empty" { return (200, [[String: Any]]()) }
                if state == "list-fails" { return (500, ["message": "The server could not load chats."]) }
                if state == "list-fails-once" {
                    reads += 1
                    if reads == 1 { return (500, ["message": "The server could not load chats."]) }
                }
                return (200, conversations)
            case "/api/messages":
                if let words = Self.searched(request) { return (200, ["messages": foundMessages(words), "nextCursor": NSNull()] as [String: Any]) }
            case "/api/convos/pin", "/api/convos/archive":
                guard let change = body["arg"] as? [String: Any],
                      let index = conversations.firstIndex(where: {
                          $0["conversationId"] as? String == change["conversationId"] as? String
                      }) else { return (404, [String: String]()) }
                conversations[index].merge(change) { $1 }
                let changed = conversations[index]
                if changed["isArchived"] as? Bool == true { conversations.remove(at: index) }
                return (200, changed)
            case "/api/files/speech/config/get":
                return (200, [
                    "sttExternal": ProcessInfo.processInfo.environment["PREVIEW_VOICEOVER_MIC"] == "1",
                    "ttsExternal": true
                ] as [String: Any])
            case "/api/files/speech/tts/manual":
                return (500, ["message": "Speech service unavailable."])
            case "/api/files/images", "/api/files":
                guard request.httpMethod == "POST" else { break }
                uploads += 1
                if state == "upload-fails" {
                    return uploads == 1 ? (400, ["message": "This picture cannot be read."]) : (502, ["message": "No answer"])
                }
                let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                let id = form.components(separatedBy: "name=\"file_id\"\r\n\r\n").dropFirst().first?
                    .components(separatedBy: "\r\n").first ?? "upload"
                return (200, Self.picture("upload-\(uploads)", 1_200, 900, id: id))
            case "/api/files/usage":
                return (200, ["held": 1])
            default:
                break
            }
            if path.hasPrefix("/images/") {
                guard !path.contains("missing") else { return (404, [String: String]()) }
                return (200, Self.drawnPicture(named: request.url?.deletingPathExtension().lastPathComponent ?? ""))
            }
            switch path {
            case "/api/files" where request.httpMethod == "DELETE":
                return (200, ["message": "deleted"])
            case "/api/files":
                // Not every file is in the list, as on a large account.
                return (200, [["file_id": "preview-file", "filename": "Budget.pdf"]])
            case "/api/files/sheet/preview":
                return state == "file-gone" ? (404, ["message": "File not found"]) : (200, ["file_id": "sheet", "status": "ready"])
            case "/api/files/catalog":
                return (200, ["files": [["file_id": "preview-file", "filename": "Budget.pdf", "filepath": "/preview/budget.pdf",
                                         "bytes": 2_048, "type": "application/pdf", "context": "message_attachment",
                                         "source": "s3", "embedded": true, "createdAt": "2026-12-20T09:00:00.000Z",
                                         "updatedAt": "2026-12-20T09:00:00.000Z"] as [String: Any]]])
            case "/api/agents/chat/active":
                return (200, ["activeJobIds": turns.filter { $0.value.isActive }.map(\.key)])
            case "/api/agents/chat/abort":
                guard let id = body["conversationId"] as? String, turns[id] != nil else { return (404, [String: String]()) }
                turns[id]?.isStopped = true
                return (200, ["success": true, "aborted": id] as [String: Any])
            default:
                break
            }
            if path.hasPrefix("/api/agents/chat/status/") {
                return status(for: String(path.dropFirst("/api/agents/chat/status/".count)))
            }
            // No server queue or steering here: the app keeps the queue itself.
            if path.hasPrefix("/api/agents/chat/queued-turns") || path.hasPrefix("/api/agents/chat/steer") {
                return (404, [String: String]())
            }
            if path.hasPrefix("/api/agents/chat/"), request.httpMethod == "POST" {
                return start(body)
            }
            if path.hasPrefix("/api/convos/") {
                let id = String(path.dropFirst("/api/convos/".count))
                return (conversations + Self.oldConversations).first { $0["conversationId"] as? String == id }.map { (200, $0) }
            }
            if state == "messages-failed", path.hasPrefix("/api/messages/") {
                return (500, ["message": "The server could not read this chat."])
            }
            // Opened once, then the newest messages fail until loaded again.
            if state == "newest-failed", path == "/api/messages/preview-0" {
                reads += 1
                if reads == 2 { return (500, ["message": "The server could not read this chat."]) }
            }
            // Not saved here and the first try fails.
            if state == "first-fails", path == "/api/messages/preview-old-1" {
                reads += 1
                if reads == 1 { return (500, ["message": "The server could not read this chat."]) }
            }
            // Found, but deleted since.
            if state == "gone", path == "/api/messages/preview-old-1" {
                return (200, Array((messages["preview-old-1"] ?? []).prefix { !Self.has(["vienna"], in: $0["text"]) }))
            }
            if path.hasPrefix("/api/messages/") {
                return (200, messages[String(path.dropFirst("/api/messages/".count))] ?? [])
            }
            return nil
        }
    }

    // MARK: - Search

    /// Long finished chats, which only a search brings up.
    private static var oldConversations: [[String: Any]] { [
        conversation(id: "preview-old-1", title: "Getting around without flying", date: "2026-11-05T18:20:00.000Z"),
        conversation(id: "preview-old-2", title: "Vienna in spring", date: "2026-10-12T10:05:00.000Z",
                     endpoint: "anthropic", model: "claude-sonnet-4-5")
    ] }

    private static func searched(_ request: URLRequest) -> [String]? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "search" }?.value?.lowercased().split(separator: " ").map(String.init)
    }

    private static func has(_ words: [String], in value: Any?) -> Bool {
        // The server also finds what is not written in the visible text.
        let words = words == ["sleeper"] ? ["vienna"] : words
        let text = (value as? String ?? "").lowercased()
        return words.allSatisfy(text.contains)
    }

    /// As the current server does it: by title or by text, newest first.
    private func found(_ words: [String]) -> [[String: Any]] {
        (conversations + Self.oldConversations).filter { conversation in
            Self.has(words, in: conversation["title"])
                || messages[conversation["conversationId"] as? String ?? ""]?.contains { Self.has(words, in: $0["text"]) } == true
        }
    }

    private func foundMessages(_ words: [String]) -> [[String: Any]] {
        (conversations + Self.oldConversations).flatMap { conversation in
            (messages[conversation["conversationId"] as? String ?? ""] ?? []).filter { Self.has(words, in: $0["text"]) }.prefix(6)
                .map { $0.merging(["title": conversation["title"]!]) { first, _ in first } }
        }
    }

    func isUnreachable(_ request: URLRequest) -> Bool {
        lock.withLock {
            if state == "lost", Self.searched(request) != nil { isDown = true }
            return isDown
        }
    }

    /// Seconds an ordinary route waits, so loading states can be captured.
    func delay(for request: URLRequest) -> TimeInterval {
        let path = request.url?.path ?? ""
        if path == "/api/files/speech/tts/manual",
           ProcessInfo.processInfo.environment["PREVIEW_TTS_MODE"] == "preparing" {
            return 25
        }
        if state == "loading", path.hasPrefix("/api/messages/") { return 20 }
        if path.hasPrefix("/images/") { return 0.6 }
        if request.httpMethod == "POST", path.hasPrefix("/api/files") { return path.hasSuffix("usage") ? 0.05 : 1.5 }
        if state == "slow-start", path == "/api/models" { return 12 }
        if Self.searched(request) != nil {
            return ProcessInfo.processInfo.environment["PREVIEW_SEARCH_DELAY"].flatMap(TimeInterval.init) ?? 0.3
        }
        return ProcessInfo.processInfo.environment["PREVIEW_DELAY"].flatMap(TimeInterval.init) ?? 0.05
    }

    private func start(_ body: [String: Any]) -> (Int, Any) {
        if state == "refused" {
            return (429, ["message": "Too many requests. Try again in a minute."])
        }
        let text = body["text"] as? String ?? ""
        let messageID = body["messageId"] as? String ?? UUID().uuidString
        var conversationID = body["conversationId"] as? String ?? "new"
        if !conversations.contains(where: { $0["conversationId"] as? String == conversationID }) {
            conversationID = LibreChatGenerationIdentity.newConversationID(
                userID: "ui-test-account", clientRequestID: body["clientRequestId"] as? String ?? ""
            )
            conversations.insert(Self.conversation(
                id: conversationID, title: "New Chat", date: "2026-12-24T09:41:00.000Z",
                endpoint: body["endpoint"] as? String ?? "openAI", model: body["model"] as? String ?? "gpt-5.2"
            ), at: 0)
        }
        let isRetry = body["isRegenerate"] as? Bool == true
        if !isRetry { messages[conversationID, default: []].append([
            "messageId": messageID, "conversationId": conversationID, "text": text, "sender": "User",
            "isCreatedByUser": true, "createdAt": "2026-12-24T09:41:00.000Z", "files": body["files"] ?? [String](),
            "parentMessageId": body["parentMessageId"] as? String ?? "00000000-0000-0000-0000-000000000000"
        ]) }
        let createdAt = Int64(1_798_105_260_000) + Int64(turns.count + messages[conversationID]!.count)
        turns[conversationID] = Turn(
            conversationID: conversationID, userMessageID: messageID,
            responseID: isRetry ? "retry-\(createdAt)" : "\(messageID)_", createdAt: createdAt, prompt: text
        )
        return (200, ["streamId": conversationID, "conversationId": conversationID, "generationCreatedAt": createdAt,
                      "generationProtocolVersion": 2, "status": "started"] as [String: Any])
    }

    private func status(for id: String) -> (Int, Any) {
        guard let turn = turns[id] else { return (200, ["active": false, "status": "complete", "generationProtocolVersion": 2] as [String: Any]) }
        return (200, ["active": turn.isActive, "streamId": id, "createdAt": turn.createdAt, "generationProtocolVersion": 2,
                      "status": turn.isActive ? "running" : (turn.isStopped ? "aborted" : "complete")] as [String: Any])
    }

    // MARK: - Event stream

    func streamID(for request: URLRequest) -> String? {
        let prefix = "/api/agents/chat/stream/"
        guard let path = request.url?.path, path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    func frames(streamID: String) -> [Frame] {
        guard let turn = lock.withLock({ turns[streamID] }) else { return [] }
        let script = Self.script(for: turn.prompt)
        let responseID = turn.responseID
        var frames = [Self.frame(0.5, ["created": true, "message": [
            "messageId": responseID, "conversationId": streamID, "parentMessageId": turn.userMessageID,
            "sender": "Assistant", "isCreatedByUser": false, "text": ""
        ] as [String: Any]])]
        for piece in Self.pieces(script.thinking, words: 3) {
            frames.append(Self.frame(0.2, ["event": "on_reasoning_delta", "data": [
                "id": "step-think", "delta": ["content": [["type": "think", "think": piece]]]
            ] as [String: Any]]))
        }
        if let tool = script.tool {
            let call: [String: Any] = ["id": "call-1", "name": tool.name, "args": tool.input, "type": "tool_call"]
            frames.append(Self.frame(0.3, ["event": "on_run_step", "data": [
                "id": "step-tool", "index": 1, "type": "tool_calls",
                "stepDetails": ["type": "tool_calls", "tool_calls": [call]] as [String: Any]
            ] as [String: Any]]))
            var result = call
            result["output"] = tool.output
            result["progress"] = 1
            frames.append(Self.frame(2.2, ["event": "on_run_step_completed", "data": ["result": [
                "id": "step-tool", "index": 1, "type": "tool_call", "tool_call": result
            ] as [String: Any]]]))
        }
        for piece in Self.pieces(script.answer, words: script.pace) {
            frames.append(Self.frame(0.3, ["event": "on_message_delta", "data": [
                "id": "step-text", "delta": ["content": [["type": "text", "text": piece]]]
            ] as [String: Any]]))
        }
        if state == "fails" { return Array(frames.prefix(frames.count / 2)) }
        if state == "question" {
            frames.append(Self.frame(0.3, ["pendingAction": [
                "actionId": "day", "streamId": streamID, "conversationId": streamID, "expiresAt": 4_102_444_800_000,
                "payload": ["type": "ask_user_question", "question": [
                    "question": "Which day suits you?", "options": ["Friday", "Saturday"]
                ] as [String: Any]] as [String: Any]
            ] as [String: Any]]))
            return frames + [Self.frame(120, [:])]
        }
        // Goes quiet after the first words, which leaves time to act and keeps
        // older builds from redrawing an open menu.
        if state == "slow" {
            return frames.enumerated().map { $0.offset == 4 ? Frame(delay: 45, data: $0.element.data) : $0.element }
        }
        let isUntitled = lock.withLock {
            conversations.contains { $0["conversationId"] as? String == streamID && $0["title"] as? String == "New Chat" }
        }
        if isUntitled { frames.append(Self.frame(0.05, ["event": "title", "data": ["title": script.title]])) }
        return frames
    }

    /// Records what was sent; false once the reader pressed Stop.
    func deliver(streamID: String, frame: Frame) -> Bool {
        lock.withLock {
            guard turns[streamID]?.isStopped == false else { return false }
            if let object = Self.object(in: frame), object["event"] as? String == "on_message_delta",
               let data = object["data"] as? [String: Any], let delta = data["delta"] as? [String: Any],
               let part = (delta["content"] as? [[String: Any]])?.first {
                turns[streamID]?.delivered += part["text"] as? String ?? ""
            }
            return true
        }
    }

    func finish(streamID: String) -> Frame {
        lock.withLock {
            guard let turn = turns[streamID] else { return Self.frame(0, ["final": true]) }
            turns[streamID]?.isActive = false
            let script = Self.script(for: turn.prompt)
            var content: [[String: Any]] = []
            if !script.thinking.isEmpty { content.append(["type": "think", "think": script.thinking]) }
            if let tool = script.tool {
                content.append(["type": "tool_call", "tool_call": [
                    "id": "call-1", "name": tool.name, "args": tool.input, "output": tool.output,
                    "type": "tool_call", "progress": 1
                ] as [String: Any]])
            }
            content.append(["type": "text", "text": turn.delivered])
            let failed = state == "fails"
            let conversation = conversations.first { $0["conversationId"] as? String == streamID }
            let model = conversation?["model"] as? String ?? "gpt-5.2"
            var response: [String: Any] = [
                "messageId": turn.responseID, "conversationId": streamID, "parentMessageId": turn.userMessageID,
                "sender": model, "isCreatedByUser": false, "text": "", "content": content,
                "endpoint": conversation?["endpoint"] as? String ?? "openAI",
                "model": model, "createdAt": "2026-12-24T09:41:05.000Z"
            ]
            if turn.isStopped { response["unfinished"] = true }
            messages[streamID, default: []].append(response)
            if let index = conversations.firstIndex(where: { $0["conversationId"] as? String == streamID }),
               conversations[index]["title"] as? String == "New Chat" {
                conversations[index]["title"] = script.title
            }
            var event: [String: Any] = ["final": true, "responseMessage": response]
            if turn.isStopped { event["aborted"] = true }
            if failed { event["error"] = ["message": "The model provider did not answer in time. Try again."] }
            return Self.frame(0.05, event)
        }
    }

    // MARK: - Content

    private struct Script {
        var title: String
        var thinking = ""
        var tool: (name: String, input: String, output: String)?
        var answer: String
        /// Words in each piece that arrives.
        var pace = 2
    }

    private static func script(for prompt: String) -> Script {
        if prompt.localizedCaseInsensitiveContains("budget") {
            return Script(title: "Trip budget", answer: richAnswer, pace: 4)
        }
        if prompt.localizedCaseInsensitiveContains("pack") {
            return Script(title: "Weekend in Lisbon", answer: """
            Pack light. Lisbon is mild in spring, but the evenings by the river are cool.

            - **Shoes** with good grip, the pavements are steep and polished
            - A light jacket for the evening
            - Sunscreen and a refillable bottle

            One small backpack is enough for two nights.
            """)
        }
        return Script(
            title: "Weekend in Lisbon",
            thinking: "The person wants a relaxed weekend, so two anchor activities a day are enough. "
                + "I should group places that are close together to avoid crossing the hills twice, "
                + "and check opening hours before I suggest a museum on Sunday.",
            tool: (name: "web_search", input: #"{"query":"Lisbon museums open Sunday"}"#,
                   output: "National Tile Museum: open 10:00 to 18:00, closed Monday."),
            answer: """
            Here is a slow weekend that keeps walking short and leaves room for long lunches.

            ## Saturday

            Start in **Alfama** before the tour groups arrive. Walk up through the small streets to the Portas do Sol viewpoint, then have coffee on the terrace.

            1. Morning: Alfama and the cathedral
            2. Lunch: grilled fish near the river
            3. Afternoon: tram to Estrela and its garden

            ## Sunday

            The National Tile Museum is open from 10:00, and it is quiet for the first hour. From there it is a short ride to the riverside.

            | Stop | Time needed | Cost |
            | --- | --- | --- |
            | Tile Museum | 90 min | Low |
            | Riverside walk | 60 min | Free |
            | Belém pastries | 30 min | Low |

            End the day at the river in Belém, where the light is best about an hour before sunset. If it rains, swap the walk for the covered market and keep the rest of the plan as it is.
            """
        )
    }

    private static let savedTitles = [
        "Sourdough starter schedule", "Quarterly budget summary", "Learn chord inversions",
        "Swift concurrency questions", "Birthday dinner ideas", "Translate a rental contract",
        "Garden plan for spring", "Interview practice"
    ]

    private static let savedTurns = [
        ("How often should I feed a new sourdough starter?",
         "Feed it **once a day** for the first week, then twice a day when it starts to rise.\n\n- Keep it near 24 °C\n- Use equal weights of flour and water\n- Throw away half before each feed"),
        ("Can you turn that into a small script that reminds me?",
         "This prints the next feeding time every time you run it:\n\n```python\nfrom datetime import datetime, timedelta\n\n# Hours from one feeding to the next\nHOURS = 12\nnext_feed = datetime.now() + timedelta(hours=HOURS)\nprint(f\"Feed the starter at {next_feed:%H:%M}\")\n```\n\nChange `HOURS` to 24 for the first week.")
    ]

    /// Every reply differs, so none of them can be drawn from another one.
    private static let longChatTurns = (1...80).map { number in
        ("Question \(number): what changed in week \(number)?", "Week \(number) in short.\n\n" + richAnswer)
    }

    /// Together less than a screen.
    private static let shortTurns = [
        ("Thank you!", "You are welcome."), ("One more thing", "Sure, what is it?"), ("Is it far?", "No, ten minutes."),
        ("Good", "Have fun!")
    ]

    private static let trainTurns = (1...24).map { number in
        number == 13
            ? ("Which way to go without a plane?", "Here is the way with one change.\n\n" + richAnswer + "\n\n## By train\n\n"
                + "- Leave after lunch, so there is time for the change.\n"
                + "- The night train to Vienna leaves at 19:40 and has beds for two.\n"
                + "- Breakfast comes with the ticket.\n\n" + richAnswer)
            : ("Question \(number) about getting around", "Answer \(number).\n\n" + richAnswer)
    }

    private static let springTurns = [
        ("When do the parks open?", "Most parks open at six in the morning."),
        ("Tell me the whole story of the garden", String(repeating: "The garden was laid out for a queen who loved long walks. ", count: 8)
            + "In one corner a periwinkle has grown since then. "
            + String(repeating: "Every spring the gardeners plant new flowers along the wide paths. ", count: 60)),
        ("And the big wheel?", "From ten in the morning until late.")
    ]

    private static func history(
        conversationID: String, turns: [(String, String)], day: String = "2026-12-23"
    ) -> [[String: Any]] {
        var parent = "00000000-0000-0000-0000-000000000000"
        return turns.enumerated().flatMap { index, turn -> [[String: Any]] in
            let time = String(format: "\(day)T%02d:%02d", 9 + index / 60, index % 60)
            let question = "\(conversationID)-user-\(index)"
            let user: [String: Any] = [
                "messageId": question, "conversationId": conversationID, "parentMessageId": parent,
                "text": turn.0, "sender": "User", "isCreatedByUser": true, "createdAt": "\(time):00.000Z"
            ]
            parent = "\(conversationID)-reply-\(index)"
            return [user, [
                "messageId": parent, "conversationId": conversationID, "parentMessageId": question,
                "text": turn.1, "sender": "GPT-5.2", "isCreatedByUser": false, "endpoint": "openAI", "model": "gpt-5.2",
                "createdAt": "\(time):30.000Z"
            ]]
        }
    }

    // MARK: - Pictures

    private static func picture(_ name: String, _ width: Int, _ height: Int, id: String? = nil) -> [String: Any] {
        ["file_id": id ?? name, "temp_file_id": id ?? name, "filename": "\(name).jpg",
         "filepath": "/images/preview/\(name)_\(width)x\(height).jpg",
         "type": "image/jpeg", "bytes": 240_000, "width": width, "height": height]
    }

    /// Hills, a sun and water: enough to see cropping, corners and sharpness.
    private static func drawnPicture(named name: String) -> Data {
        let numbers = name.components(separatedBy: "_").last?.components(separatedBy: "x").compactMap(Double.init) ?? []
        let size = numbers.count == 2 ? CGSize(width: numbers[0], height: numbers[1]) : CGSize(width: 1_200, height: 900)
        let hue = CGFloat(name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % 100) / 100
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            UIColor(hue: hue, saturation: 0.35, brightness: 0.95, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let unit = min(size.width, size.height)
            UIColor(hue: hue + 0.1, saturation: 0.6, brightness: 1, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: size.width * 0.65, y: size.height * 0.15, width: unit * 0.22, height: unit * 0.22))
            for (index, top) in [0.45, 0.58, 0.72].enumerated() {
                let hills = CGMutablePath()
                hills.move(to: CGPoint(x: 0, y: size.height))
                hills.addLine(to: CGPoint(x: 0, y: size.height * (top + 0.1)))
                hills.addCurve(
                    to: CGPoint(x: size.width, y: size.height * (top + 0.05)),
                    control1: CGPoint(x: size.width * 0.3, y: size.height * (top - 0.15)),
                    control2: CGPoint(x: size.width * 0.6, y: size.height * (top + 0.2))
                )
                hills.addLine(to: CGPoint(x: size.width, y: size.height))
                hills.closeSubpath()
                UIColor(hue: hue, saturation: 0.5, brightness: 0.75 - CGFloat(index) * 0.18, alpha: 1).setFill()
                context.cgContext.addPath(hills)
                context.cgContext.fillPath()
            }
        }
    }

    private static var pictureHistory: [[String: Any]] {
        let files: [(String, [[String: Any]], String)] = [
            ("Where was this taken?", [picture("valley", 1_600, 1_200)], "It looks like a valley with low hills and a lake."),
            ("And this one, in portrait?", [picture("tower", 900, 1_600)], "The same hills, from a higher place."),
            ("Which of these five is best for a card?", (1 ... 5).map { picture("card-\($0)", 1_200, 900 + $0 * 60) },
             "The third one has the calmest sky."),
            ("One wide picture and the plan as a file.", [
                picture("panorama", 3_000, 700),
                ["file_id": "plan", "filename": "Dinner plan.pdf", "filepath": "/uploads/plan.pdf",
                 "type": "application/pdf", "bytes": 48_000]
            ], "Got both."),
            ("", [picture("no-words", 1_200, 1_200)], "A picture without a question. What should I look for?"),
            ("Did this one arrive?", [picture("missing", 1_200, 900)], "I cannot open it.")
        ]
        var messages = history(conversationID: "preview-4", turns: files.map { ($0.0, $0.2) })
        for (index, entry) in files.enumerated() { messages[index * 2]["files"] = entry.1 }
        messages[5]["content"] = [
            ["type": "text", "text": "The third one has the calmest sky. Here is a card made from it:"],
            ["type": "image_file", "image_file": picture("answer", 1_024, 1_024).filter { $0.key != "type" }]
        ] as [[String: Any]]
        return messages
    }

    private static var practiceHistory: [[String: Any]] {
        var messages = history(conversationID: "preview-2", turns: [
            ("Which inversion is meant here, and how do I practise it?",
             "The first inversion: the third is in the bass. Play it slowly in both hands, then move to the next chord.")
        ])
        messages[0]["files"] = [["file_id": "sheet", "filename": "Practice sheet.pdf", "filepath": "/uploads/sheet.pdf",
                                 "type": "application/pdf", "bytes": 48_000] as [String: Any]]
        messages[0]["quotes"] = ["Put the third in the bass and keep the top note."]
        return messages
    }

    /// The last reply has a word that only its thinking says. The server looks
    /// through that too.
    private static var springHistory: [[String: Any]] {
        var messages = history(conversationID: "preview-old-2", turns: springTurns, day: "2026-10-12")
        let answer = messages[5]["text"] as? String ?? ""
        let thinking = "They ask about the wheel, not the carousel next to it."
        messages[5]["text"] = thinking + " " + answer
        messages[5]["content"] = [["type": "think", "think": thinking], ["type": "text", "text": answer]]
        return messages
    }

    private static let richAnswer = """
    Here is a budget for **three days in Lisbon** for two people. Prices are rough, so leave some room.

    ## Where the money goes

    1. **Getting there**
       - Flights or a night train
       - Airport transfer, about `€12`
    2. **Sleeping**: a small hotel near the centre
    3. **Eating**: one long lunch a day

    | Item | Per day | Days | Total | Notes |
    | :-- | --: | --: | --: | :-- |
    | Hotel | €110 | 3 | €330 | Breakfast included, city tax is paid on arrival |
    | Food | €70 | 3 | €210 | One long lunch and a light dinner |
    | Trams and trains | €14 | 3 | €42 | Day ticket for two |
    | Museums | €20 | 2 | €40 | Closed on Monday |

    > Book the hotel first. It is the largest amount and the one that changes most.

    ### Keep track of it

    This adds up what you spent and shows what is left:

    ```python
    budget = {"hotel": 330, "food": 210, "transport": 42, "museums": 40}

    def left(spent: dict[str, float], total: float = sum(budget.values())) -> float:
        return total - sum(spent.values())

    print(f"Left: €{left({'food': 64.5, 'transport': 14}):.2f}")
    ```

    ---

    Change the numbers in the first line to match your trip. The [museum site](https://example.com) lists current prices.
    """

    private static func conversation(
        id: String, title: String, date: String, endpoint: String = "openAI", model: String = "gpt-5.2"
    ) -> [String: Any] {
        ["conversationId": id, "title": title, "endpoint": endpoint, "endpointType": endpoint, "model": model,
         "createdAt": date, "updatedAt": date, "isArchived": false]
    }

    /// Splits on spaces while keeping them, so the pieces join to the original.
    private static func pieces(_ text: String, words: Int) -> [String] {
        var pieces: [String] = []
        var current = ""
        var count = 0
        for character in text {
            current.append(character)
            guard character == " " || character == "\n" else { continue }
            count += 1
            if count == words {
                pieces.append(current)
                current = ""
                count = 0
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    private static func frame(_ delay: TimeInterval, _ object: [String: Any]) -> Frame {
        // Source-controlled literals: a failure here is a fixture bug.
        let json = try! JSONSerialization.data(withJSONObject: object)
        return Frame(delay: delay, data: Data("data: ".utf8) + json + Data("\n\n".utf8))
    }

    private static func object(in frame: Frame) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: frame.data.dropFirst("data: ".utf8.count)) as? [String: Any]
    }
}

/// The small controls of the app next to each other, in the surroundings they
/// have on their own screens, so one that looks or moves differently shows.
struct PreviewScreens: View {
    nonisolated static let quotes = ["Every day except Monday, from 10 to 6.",
        "The market is five minutes from the museum. It opens at eight on Fridays. " +
        String(repeating: "Take the tram from the station. ", count: 300)]
    static let state = ProcessInfo.processInfo.arguments.contains("-ui-preview")
        ? ProcessInfo.processInfo.environment["PREVIEW_STATE"] ?? "" : ""
    static let isRequested = ["controls", "buttons", "buttons-old", "approval", "shared-chat"].contains(state)

    var body: some View {
        switch Self.state {
        case "controls": PreviewControls()
        case "approval": PreviewApproval()
        case "shared-chat":
            NavigationStack {
                SharedSnapshotView(
                    shareID: .init(rawValue: "preview"), baseURL: URL(string: "https://ui-test.invalid")!,
                    repository: PreviewSharedChat(), canFork: false, onUnauthorized: {}, onForked: { _ in }
                )
            }
        default: PreviewButtons(isOld: Self.state == "buttons-old")
        }
    }
}

/// Every place with a filled main button, usable on the left and switched off
/// on the right. The old look is kept here only for the comparison.
private struct PreviewButtons: View {
    struct Place {
        let screen: String
        let title: String
        var symbol: String?
        var working: String?
        var isWide = false
        var isLarge = false
        var isShare = false
        var wasGlass = false
    }

    static let places: [Place] = [
        .init(screen: "Terms of service", title: "Accept", working: "Accepting…", isWide: true, wasGlass: true),
        .init(screen: "Sign-up, finished", title: "Return to sign in", wasGlass: true),
        .init(screen: "Sign-up", title: "Create account", working: "Creating account…", isWide: true, wasGlass: true),
        .init(screen: "Password help, link", title: "Open reset link", symbol: "arrow.up.right.square", wasGlass: true),
        .init(screen: "Password help", title: "Send recovery instructions", working: "Requesting…", isWide: true, wasGlass: true),
        .init(screen: "Lock screen", title: "Unlock", wasGlass: true),
        .init(screen: "Chat could not be loaded", title: "Try again"),
        .init(screen: "File made by a reply", title: "Download", symbol: "arrow.down.circle"),
        .init(screen: "Tool approval", title: "Submit decision"),
        .init(screen: "Several questions", title: "Submit answers"),
        .init(screen: "One question", title: "Submit"),
        .init(screen: "Direction not sent", title: "Send as next message"),
        .init(screen: "Dictation, recording", title: "Stop and transcribe", symbol: "stop.fill", isWide: true, isLarge: true),
        .init(screen: "Dictation, interrupted", title: "Transcribe captured audio", symbol: "text.badge.checkmark", isWide: true, isLarge: true),
        .init(screen: "Dictation, failed", title: "Retry transcription", isWide: true, isLarge: true),
        .init(screen: "Dictation, not allowed", title: "Open Settings"),
        .init(screen: "Dictation, once more", title: "Try recording again"),
        .init(screen: "No bookmarks", title: "New bookmark"),
        .init(screen: "Chat list could not be loaded", title: "Try again"),
        .init(screen: "Downloaded file", title: "Share or save file", symbol: "square.and.arrow.up", isWide: true, isShare: true),
        .init(screen: "Sharing could not be loaded", title: "Try again"),
        .init(screen: "Share a chat", title: "Create shared link"),
        .init(screen: "Share a chat, link", title: "Share link", symbol: "square.and.arrow.up", isWide: true, isShare: true),
        .init(screen: "Shared chat could not be loaded", title: "Try again")
    ]

    let isOld: Bool
    private let page = Int(ProcessInfo.processInfo.environment["PREVIEW_PAGE"] ?? "") ?? 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(page * 6..<page * 6 + 6, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Self.places[index].screen).font(.caption).foregroundStyle(.secondary)
                            HStack {
                                button(Self.places[index], isWorking: false).accessibilityIdentifier("main-\(index)")
                                button(Self.places[index], isWorking: true).disabled(true)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .navigationTitle(isOld ? "Before" : "Main buttons")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private func button(_ place: Place, isWorking: Bool) -> some View {
        Group {
            if place.isShare {
                ShareLink(item: URL(string: "https://example.org/shared")!) { label(place, isWorking: false) }
            } else {
                Button {} label: { label(place, isWorking: isWorking) }
            }
        }
        .modifier(Look(isOld: isOld, wasGlass: place.wasGlass))
        .controlSize(place.isLarge ? .large : .regular)
    }

    private func label(_ place: Place, isWorking: Bool) -> some View {
        HStack {
            if isWorking, place.working != nil { ProgressView() }
            if let symbol = place.symbol {
                Label(place.title, systemImage: symbol)
            } else {
                Text(isWorking ? place.working ?? place.title : place.title)
            }
        }
        .frame(maxWidth: place.isWide ? .infinity : nil)
    }

    private struct Look: ViewModifier {
        let isOld: Bool
        let wasGlass: Bool

        func body(content: Content) -> some View {
            if !isOld {
                content.buttonStyle(.main)
            } else if wasGlass, #available(iOS 26.0, *) {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct PreviewApproval: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    PendingInteractionView(interaction: .toolApproval(.init(
                        id: "approval", toolName: "calendar", items: [.init(
                            id: "call", name: "Create event", arguments: "{\"title\": \"Feed the starter\"}",
                            summary: "Adds an event to your calendar.", allowedDecisions: [.approve, .reject]
                        )]
                    )), isResponding: false) { _, _, _ in }
                    PendingInteractionView(interaction: .userQuestion(.init(
                        id: "question", prompt: "Which day suits you?", options: ["Friday", "Saturday"]
                    )), isResponding: false) { _, _, _ in }
                }
                .padding()
            }
            .navigationTitle("Approval")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct PreviewSharedChat: SharedSnapshotRepository {
    func sharedSnapshot(for shareID: SharedLinkID) -> SharedConversationSnapshot {
        let data = try! JSONSerialization.data(withJSONObject: [
            "shareId": shareID.rawValue, "conversationId": "preview", "title": "Friday plans",
            "messages": [
                ["messageId": "one", "conversationId": "preview", "isCreatedByUser": true,
                 "quotes": PreviewScreens.quotes, "text": "Can we do both on Friday?"] as [String: Any],
                ["messageId": "two", "parentMessageId": "one", "conversationId": "preview", "sender": "Assistant",
                 "text": "Yes. Visit the market first and walk over to the museum after lunch."]
            ]
        ] as [String: Any])
        return try! JSONDecoder().decode(SharedConversationSnapshotDTO.self, from: data).domainModel()
    }

    func forkSharedConversation(_ request: SharedConversationForkRequest) throws -> SharedConversationForkResult {
        throw CancellationError()
    }
}

struct PreviewControls: View {
    private let secret = "sk-preview-4f1c"

    var body: some View {
        NavigationStack {
            Form {
                Section("Reply: code") { CodeBlock(language: "python", code: "print(\"Left: 12\")") }
                Section("Reply: actions") {
                    ReplyActionRow(
                        answer: { "Answer" }, regenerate: {},
                        readAloud: .init(title: "Read response aloud", systemImage: "speaker.wave.2", accessibilityHint: ""),
                        onReadAloud: {}
                    ) { Button("Select text") {} }
                }
                Section("Reply: a step") {
                    ReplyStepDisclosure(title: "Thought for 12 seconds", state: .done, systemImage: "lightbulb") { Text("Details") }
                }
                Section("Settings: new API key") { CopyButton(title: "Copy key", text: secret) }
                Section("Agent: agent ID") {
                    LabeledContent("Agent ID") {
                        CopyButton(title: "agent_preview", copiedTitle: "agent_preview", spokenTitle: "Copy agent ID", text: "agent_preview")
                            .labelStyle(.titleAndIcon)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Section("Sign-in: setup key") {
                    HStack {
                        Text(secret).font(.system(.body, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
                        CopyButton(title: "Copy setup key", text: secret).labelStyle(.iconOnly)
                    }
                }
            }
            .navigationTitle("Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                CopyButton(title: "Copy artifact source", text: secret).labelStyle(.iconOnly)
            }
        }
    }
}

/// Writes how long after the last letter the first chats were there, and when
/// the search had finished. Asked on every screen update, in both builds.
@MainActor
final class PreviewSearchMeter: NSObject {
    static let shared = PreviewSearchMeter()

    struct Rows {
        var usable = 0
        var isDone = false
    }

    private let path = ProcessInfo.processInfo.environment["PREVIEW_SEARCH_METER"]
    private var link: CADisplayLink?
    private var rows: () -> Rows = { Rows() }
    private var query = ""
    private var typedAt = 0.0
    private var firstAt: Double?
    private var isWritten = true

    func typed(_ query: String, rows: @escaping () -> Rows) {
        guard path != nil else { return }
        self.query = query
        self.rows = rows
        typedAt = CACurrentMediaTime()
        firstAt = nil
        isWritten = query.isEmpty
        guard link == nil else { return }
        link = CADisplayLink(target: self, selector: #selector(update))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func update() {
        guard !isWritten, let path else { return }
        let now = CACurrentMediaTime()
        let current = rows()
        if firstAt == nil, current.usable > 0 { firstAt = now }
        guard current.isDone, now > typedAt + 0.05 else { return }
        isWritten = true
        let line = String(
            format: "%@ first_ms=%.0f done_ms=%.0f rows=%d\n", query.replacingOccurrences(of: " ", with: "_"),
            ((firstAt ?? now) - typedAt) * 1_000, (now - typedAt) * 1_000, current.usable
        )
        let earlier = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (earlier + line).write(toFile: path, atomically: true, encoding: .utf8)
    }
}

/// Writes the time between screen updates to a file, so scrolling can be
/// compared between two builds. A long gap means the app was busy drawing.
@MainActor
private final class PreviewFrameMeter: NSObject {
    static let shared = PreviewFrameMeter()

    private var link: CADisplayLink?
    private var file: FileHandle?
    private var lastUpdate = CACurrentMediaTime()
    private var lines = ""
    private var lastWork = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)

    func start(path: String) {
        guard FileManager.default.createFile(atPath: path, contents: nil) else { return }
        file = FileHandle(forWritingAtPath: path)
        link = CADisplayLink(target: self, selector: #selector(update))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func update() {
        let now = CACurrentMediaTime()
        lines += "\(Date().timeIntervalSince1970) \(now - lastUpdate)\n"
        let work = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        // Busy or only waiting? The main thread's own time tells.
        if now - lastUpdate > 1 {
            PreviewWay.append(
                String(format: "stood %.1f s, worked %.1f s\n", now - lastUpdate, Double(work - lastWork) / 1_000_000_000),
                to: "/tmp/preview-stood.txt"
            )
        }
        lastWork = work
        lastUpdate = now
        guard lines.utf8.count > 2_000 else { return }
        try? file?.write(contentsOf: Data(lines.utf8))
        lines = ""
    }
}

/// What the chat does on its way to a place, for the tests to read.
@MainActor
enum PreviewWay {
    /// Not while speed is measured: writing takes time, too.
    private static let isOn = UIPreviewServer.current != nil && ProcessInfo.processInfo.environment["PREVIEW_METER"] == nil

    static func log(_ text: @autoclosure () -> String) {
        guard isOn else { return }
        append(
            String(format: "%.3f ", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 10_000)) + text() + "\n",
            to: "/tmp/preview-way.txt"
        )
    }

    static func append(_ line: String, to path: String) {
        let url = URL(fileURLWithPath: path)
        if let file = try? FileHandle(forWritingTo: url) {
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: Data(line.utf8))
            try? file.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
#endif
