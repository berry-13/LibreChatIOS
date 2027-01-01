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

struct TabletNavigationActions {
    let newChat: @MainActor () -> Void
    let settings: @MainActor () -> Void
    let search: @MainActor () -> Void
    let toggleSidebar: @MainActor () -> Void
}

struct TabletComposerActions {
    let owner: ObjectIdentifier
    let send: @MainActor () -> Void
    let stop: @MainActor () -> Void
}

extension View {
    /// Hands the keyboard commands what the view can do, each time it is drawn.
    func offeringTabletKeys(_ offer: () -> Void) -> Self {
        offer()
        return self
    }
}

/// No command is switched off by state: the iPad menu can keep the state it was
/// built with and then drops the key. Each one asks the window when pressed.
private struct TabletCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New chat") { LiveSceneActivity.typedIn?.tabletNavigation?.newChat() }
                .keyboardShortcut("n")
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings") { LiveSceneActivity.typedIn?.tabletNavigation?.settings() }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .sidebar) {
            Button("Toggle sidebar") { LiveSceneActivity.typedIn?.tabletNavigation?.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.control, .command])
        }
        CommandMenu("Chat") {
            Button("Search chats") { LiveSceneActivity.typedIn?.tabletNavigation?.search() }
                .keyboardShortcut("f")
            Button("Send or queue message") { LiveSceneActivity.typedIn?.tabletComposer?.send() }
                .keyboardShortcut(.return, modifiers: .command)
            Button("Stop response") { LiveSceneActivity.typedIn?.tabletComposer?.stop() }
                .keyboardShortcut(".")
        }
    }
}
