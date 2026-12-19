import SwiftUI

@main
struct PokemonTrackerApp: App {
    @State private var library: Library
    @State private var session: Session
    @State private var currency: CurrencyStore

    init() {
        let library = Library()
        _library = State(initialValue: library)
        _session = State(initialValue: Session())
        _currency = State(initialValue: CurrencyStore.shared)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(session)
                .environment(currency)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    session.section = .photo
                    PhotoIDStore.shared.importOpened(url)
                }
                .task {
                    while !Task.isCancelled {
                        PhotoIDStore.shared.ingestBotInbox()
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
        }
    }
}
