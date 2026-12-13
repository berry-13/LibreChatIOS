import DesignKit
import LibreChatDomain
import SwiftUI

struct PhotoImportTooLarge: LocalizedError {
    let limit: Int
    var errorDescription: String? {
        "That photo is too large to attach (over \(limit / 1_048_576) MB)."
    }
}
