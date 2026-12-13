import LibreChatDomain
import SwiftUI

private struct ServerImageFetchKey: EnvironmentKey {
    static let defaultValue = ServerImageFetchAction { _ in nil }
}

extension EnvironmentValues {
    var fetchServerImage: ServerImageFetchAction {
        get { self[ServerImageFetchKey.self] }
        set { self[ServerImageFetchKey.self] = newValue }
    }
}
