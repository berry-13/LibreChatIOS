import DesignKit
import LibreChatDomain
import SwiftUI

struct ArtifactWorkspacePresentationModifier<Workspace: View>: ViewModifier {
    @Binding var selection: ArtifactWorkspaceSelection?
    let mode: ArtifactWorkspacePresentationMode
    private let workspace: (ArtifactWorkspaceSelection, Bool) -> Workspace

    init(
        selection: Binding<ArtifactWorkspaceSelection?>,
        mode: ArtifactWorkspacePresentationMode,
        @ViewBuilder workspace: @escaping (ArtifactWorkspaceSelection, Bool) -> Workspace
    ) {
        _selection = selection
        self.mode = mode
        self.workspace = workspace
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if mode == .navigation {
            content.navigationDestination(item: $selection) { selection in
                workspace(selection, false)
                    .id(selection.id)
            }
        } else {
            content.inspector(isPresented: inspectorIsPresented) {
                if let selection {
                    NavigationStack {
                        workspace(selection, true)
                            .id(selection.id)
                    }
                    .inspectorColumnWidth(min: 340, ideal: 460, max: 640)
                }
            }
        }
    }

    private var inspectorIsPresented: Binding<Bool> {
        Binding(
            get: { selection != nil },
            set: { isPresented in
                if !isPresented { selection = nil }
            }
        )
    }
}
