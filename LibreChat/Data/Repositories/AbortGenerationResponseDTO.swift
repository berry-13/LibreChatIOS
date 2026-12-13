import Foundation
import LibreChatDomain
import LibreChatProtocol

struct AbortGenerationResponseDTO: Decodable, Sendable {
    let success: Bool?
    /// Current LibreChat returns the aborted stream id here; older fixtures
    /// have also used a boolean, so keep the acknowledgement value permissive.
    let aborted: JSONValue?
    let persistenceFailed: Bool?
    let settled: Bool?
    let code: String?
    let pendingSteers: [JSONValue]?
}
