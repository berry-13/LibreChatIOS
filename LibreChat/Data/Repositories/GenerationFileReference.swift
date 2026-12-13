import Foundation
import LibreChatDomain
import LibreChatProtocol

struct GenerationFileReference: Encodable, Sendable {
    let fileID: String

    private enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
    }
}
