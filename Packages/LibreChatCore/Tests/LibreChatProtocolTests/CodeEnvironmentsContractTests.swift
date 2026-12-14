import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

/// The web's code environment settings: the worker command it prints, the
/// permission it shows, and when it offers the screen at all.
struct CodeEnvironmentsContractTests {
    @Test func workerCommandQuotesLikeTheWeb() {
        let pairing = CodeWorkerPairing(workerId: "w'1", code: "C0DE", expiresAt: "2026-12-14T20:00:00.000Z", endpoint: "https://x.test")
        #expect(CodeWorkerShell.posix.setupCommand(for: pairing) == """
        librechat-code pair 'https://x.test' 'C0DE' --worker-id 'w'\\''1'
        LIBRECHAT_CODE_WORKER_ID='w'\\''1' librechat-code run --default-workspace --allow-workspace-writes --allow-workspace-commands
        """)
        #expect(CodeWorkerShell.powershell.setupCommand(for: pairing) == """
        librechat-code pair 'https://x.test' 'C0DE' --worker-id 'w''1'
        $env:LIBRECHAT_CODE_WORKER_ID = 'w''1'
        librechat-code run --default-workspace --allow-workspace-writes --allow-workspace-commands
        """)
        #expect(pairing.expiry != nil)
    }

    @Test func listDecodesPermissionsAndAvailability() throws {
        let json = """
        {"environments": [{"id": "e1", "resourceId": "r1", "name": "VM", "type": "attached", "canEdit": true, "canDelete": true,
          "configSchema": {"permissions": {"fileWrite": {"allowed": ["allow", "ask", "later"], "default": "ask"}}},
          "settings": {"permissions": {"fileWrite": "deny"}}}],
         "controlPlanes": [{"id": "cp", "name": "Main"}]}
        """
        let list = try JSONDecoder().decode(CodeEnvironmentList.self, from: Data(json.utf8))
        let environment = try #require(list.environments.first)
        #expect(environment.editablePermissions == [.fileWrite])
        let field = try #require(environment.configSchema?.permissions?.fileWrite)
        #expect(field.allowed == [.allow, .ask])
        // A saved choice the deployment no longer allows shows its default.
        #expect(field.effective(environment.settings?.permission(.fileWrite)) == .ask)
        #expect(field.effective(.allow) == .allow)

        func endpoints(_ capability: String) -> JSONValue {
            .object(["agents": .object(["capabilities": .array([.string(capability)])])])
        }
        #expect(LibreChatCodeEnvironmentsAPI.isAvailable(endpoints: endpoints("stateful_code_sessions")))
        #expect(!LibreChatCodeEnvironmentsAPI.isAvailable(endpoints: endpoints("execute_code")))
    }
}
