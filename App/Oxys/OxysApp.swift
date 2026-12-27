import SwiftUI

@main
struct OxysApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = AppStore()

    init() { DevHooks.start() }

    var body: some Scene {
        WindowGroup("Oxys", id: "main") {
            SessionWindowRoot(store: store)
                .frame(minWidth: 480, minHeight: 320)
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            TableCommands(store: store)
            #if OXYS_DEV_HOOKS
            if KeySpikeSetup.enabled { KeySpikeCommands() }
            #endif
        }

        Window("Light Table", id: "light-table") {
            LightTableWindowView(model: store.lightTable)
                .frame(minWidth: 540, minHeight: 380)
        }
        .defaultSize(width: 1020, height: 700)
        .commandsRemoved()

        Settings {
            SettingsView(store: store)
        }
    }
}

private struct SessionWindowRoot: View {
    let store: AppStore
    @State private var session: SessionModel?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            #if OXYS_DEV_HOOKS
            if KeySpikeSetup.enabled {
                KeySpikeView()
            } else if let session {
                FolderView(model: session)
            } else {
                Color.clear
            }
            #else
            if let session {
                FolderView(model: session)
            } else {
                Color.clear
            }
            #endif
        }
        .onAppear {
            store.openSwiftUIWindow = { openWindow(id: "main") }
            store.openLightTableWindow = { openWindow(id: "light-table") }
            if session == nil {
                session = store.makeSession()
            }
        }
    }
}
