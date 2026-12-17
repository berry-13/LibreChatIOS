import Foundation
import LibreChatProtocol
import Testing

struct LangfuseTests {
    @Test func syncRequiresBothPromptFlagsAndCanExistWithoutTracing() throws {
        var config = try JSONDecoder().decode(StartupConfigDTO.self, from: Data("{}".utf8))
        config.langfusePromptManageAccess = true
        #expect(LangfuseAccess(config) == nil)
        config.langfusePromptSyncAccess = true
        let access = try #require(LangfuseAccess(config))
        #expect(!access.connection)
        #expect(access.canSync)
        config.langfusePromptManageAccess = false
        #expect(LangfuseAccess(config)?.canSync == false)
    }

    @Test func storedCredentialsCanOnlyBeReusedForTheSameDestination() throws {
        let status = try JSONDecoder().decode(LangfuseStatus.self, from: Data(#"""
        {"configured":true,"enabled":true,"destination":"old","publicKey":"fixture",
         "destinations":[{"key":"new","baseUrl":"https://example.org"}],
         "promptSync":{"available":true,"enabled":true}}
        """#.utf8))
        var draft = LangfuseCredentials(destination: status.initialDestination)
        #expect(!draft.canTest(status))
        let disable = try draft.save(status, enabled: false)
        let data = try #require(disable.body)
        let payload = try JSONDecoder().decode(JSONValue.self, from: data).objectValue
        #expect(payload?["enabled"] == .bool(false))
        #expect(payload?["secretKey"] == nil)
        #expect(throws: LibreChatProtocolError.self) { try draft.save(status, enabled: true) }
        draft.destination = "new"
        #expect(!draft.canTest(status))
        draft.publicKey = "replacement"
        draft.secretKey = UUID().uuidString
        #expect(draft.canTest(status))
        let request = try draft.test(status)
        #expect(request.path == "api/admin/langfuse/connection/test")
        #expect(request.retryPolicy == .never)
    }

    @Test func syncIsSingleAttemptAndCanReportPartialCounts() throws {
        let request = LangfuseAPI.sync()
        #expect(request.method == .post)
        #expect(request.retryPolicy == .never)
        let result = try JSONDecoder().decode(LangfuseSyncResult.self, from: Data(#"""
        {"created":1,"unchanged":2,"skipped":3,"complete":false}
        """#.utf8))
        #expect(result.complete == false)
        let revision = LangfuseAPI.prompt("team/intro", version: 3)
        #expect(revision.pathComponents?.last == "team/intro")
        #expect(revision.queryItems == [URLQueryItem(name: "version", value: "3")])
    }
}
