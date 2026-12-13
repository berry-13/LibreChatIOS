import LibreChatDomain
import LibreChatProtocol
import XCTest
@testable import LibreChat

struct FiniteGenerationStreamTransport: EventStreamTransport {
    let eventsToSend: [ServerSentEvent]

    init(events: [ServerSentEvent]) {
        eventsToSend = events
    }

    func events(request: URLRequest) async -> AsyncThrowingStream<ServerSentEvent, Error> {
        AsyncThrowingStream { continuation in
            for event in eventsToSend { continuation.yield(event) }
            continuation.finish()
        }
    }
}
