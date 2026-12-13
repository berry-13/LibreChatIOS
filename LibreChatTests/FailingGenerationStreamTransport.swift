import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

struct FailingGenerationStreamTransport: EventStreamTransport {
    let error: LibreChatProtocolError

    func events(request: URLRequest) async -> AsyncThrowingStream<ServerSentEvent, Error> {
        AsyncThrowingStream { continuation in continuation.finish(throwing: error) }
    }
}
