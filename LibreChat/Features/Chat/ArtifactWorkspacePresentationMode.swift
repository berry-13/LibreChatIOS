import DesignKit
import LibreChatDomain
import SwiftUI

enum ArtifactWorkspacePresentationMode: Equatable {
    case navigation
    case inspector

    init(isPhone: Bool) {
        self = isPhone ? .navigation : .inspector
    }
}
