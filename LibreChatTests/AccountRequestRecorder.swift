import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

final class AccountRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    var count: Int { lock.withLock { requests.count } }

    func record(_ request: URLRequest) {
        lock.withLock { requests.append(request) }
    }
}
