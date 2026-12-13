import Foundation
import LibreChatDomain
import LibreChatProtocol

enum GenerationRecoveryTrigger: Equatable, Sendable {
    case foreground
    case connectivity
}
