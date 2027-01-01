import SwiftUI
import SwiftData

@main
struct LibreChatApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let dependencies: AppDependencies
    @State private var model: AppModel

    init() {
        #if DEBUG
        let dependencies = ProcessInfo.processInfo.arguments.contains("-ui-test-fixtures")
            ? AppDependencies.uiTestFixtures()
            : AppDependencies.live()
        #else
        let dependencies = AppDependencies.live()
        #endif
        self.dependencies = dependencies
        _model = State(initialValue: AppModel(dependencies: dependencies))
    }

    var body: some Scene {
        WindowGroup {
            AppRootView(model: model)
                .modelContainer(dependencies.modelContainer)
                .environment(\.fetchServerImage, ServerImageFetchAction { url in
                    try? await model.imageData(at: url)
                })
        }
        .commands {
            if UIDevice.current.userInterfaceIdiom == .pad {
                TabletCommands()
            }
        }
        // Read here, the phase is one value for all windows, so it is watched
        // once and not in each window: a closed window would never be counted
        // off again, and leaving the app would no longer lock it.
        .onChange(of: scenePhase) { oldPhase, newPhase in
            // One transition emits .inactive then .background; only the
            // active→inactive edge counts.
            if newPhase == .active, oldPhase != .active {
                model.sceneBecameActive()
            }
            if oldPhase == .active, newPhase != .active {
                model.sceneResignedActive()
            }
        }
    }
}

extension FocusedValues {
    @Entry var tabletNavigation: TabletNavigationActions?
    @Entry var tabletComposer: TabletComposerActions?
}

struct TabletNavigationActions {
    let newChat: @MainActor () -> Void
    let settings: @MainActor () -> Void
    let search: @MainActor () -> Void
    let toggleSidebar: @MainActor () -> Void
    let isOffline: Bool
}

struct TabletComposerActions {
    let send: (@MainActor () -> Void)?
    let stop: (@MainActor () -> Void)?
}

private struct TabletCommands: Commands {
    @FocusedValue(\.tabletNavigation) private var navigation
    @FocusedValue(\.tabletComposer) private var composer

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New chat") { navigation?.newChat() }
                .keyboardShortcut("n")
                .disabled(navigation?.isOffline != false)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings") { navigation?.settings() }
                .keyboardShortcut(",")
                .disabled(navigation == nil)
        }
        CommandGroup(replacing: .sidebar) {
            Button("Toggle sidebar") { navigation?.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .disabled(navigation == nil)
        }
        CommandMenu("Chat") {
            Button("Search chats") { navigation?.search() }
                .keyboardShortcut("f")
                .disabled(navigation == nil)
            Button("Send or queue message") { composer?.send?() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(composer?.send == nil)
            Button("Stop response") { composer?.stop?() }
                .keyboardShortcut(".")
                .disabled(composer?.stop == nil)
        }
    }
}
