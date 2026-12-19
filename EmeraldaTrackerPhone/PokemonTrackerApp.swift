import SwiftUI

@main
struct PokemonTrackerApp: App {
    @State private var library: Library
    @State private var session: Session
    @State private var currency: CurrencyStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let library = Library()
        _library = State(initialValue: library)
        _session = State(initialValue: Session())
        _currency = State(initialValue: CurrencyStore.shared)
        SyncEngine.shared.attach(library)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { SyncEngine.shared.syncSoon() }
                }
                .environment(library)
                .environment(session)
                .environment(currency)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    // A photo shared to the app goes straight to Photo ID.
                    session.section = .photo
                    let scoped = url.startAccessingSecurityScopedResource()
                    let copy = CardScanStore.tempFolder.appendingPathComponent(url.lastPathComponent)
                    try? FileManager.default.removeItem(at: copy)
                    if (try? FileManager.default.copyItem(at: url, to: copy)) != nil {
                        CardScanStore.shared.add([copy])
                    }
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
        }
    }
}
