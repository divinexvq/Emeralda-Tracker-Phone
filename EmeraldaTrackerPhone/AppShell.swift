import SwiftUI

// MARK: - Session strip

/// A glass strip above the tab bar while a bundle, trade or show is open. Tap to open it.
struct SessionAccessory: ViewModifier {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library

    private var active: Bool {
        session.bundleOpen || session.tradeOpen || library.activeShow != nil
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: active) {
                SessionStrip()
            }
        } else {
            content.overlay(alignment: .bottom) {
                if active {
                    SessionStrip()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular.interactive(), in: Capsule())
                        .padding(.horizontal, 20)
                        .padding(.bottom, 74)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Motion.smooth, value: active)
        }
    }
}

private struct SessionStrip: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library

    var body: some View {
        HStack(spacing: 14) {
            if let show = library.activeShow {
                Button {
                    SoundFX.shared.play(.whoosh)
                    session.showShowLog()
                } label: {
                    HStack(spacing: 6) {
                        LiveDot()
                        Text(show.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                }
            }
            if session.bundleOpen {
                Button {
                    SoundFX.shared.play(.whoosh)
                    session.showBundleSheet()
                } label: {
                    Label("Bundle · \(session.bundleLines.reduce(0) { $0 + $1.quantity })", systemImage: "square.stack.3d.up.fill")
                        .font(.system(size: 13, weight: .semibold))
                }
            }
            if session.tradeOpen {
                Button {
                    SoundFX.shared.play(.whoosh)
                    session.showTradeSheet()
                } label: {
                    Label("Trade · \(session.tradeOffers.count) out · \(session.tradeLines.count) in", systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 13, weight: .semibold))
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(Theme.text)
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .lineLimit(1)
    }
}

private struct LiveDot: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().fill(Theme.down.opacity(0.4)).frame(width: 12, height: 12)
                .scaleEffect(pulse ? 1.6 : 0.8).opacity(pulse ? 0 : 1)
            Circle().fill(Theme.down).frame(width: 7, height: 7)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

// MARK: - Activity

/// Sold and Shows in one tab.
struct ActivityView: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library

    var body: some View {
        VStack(spacing: 0) {
            Picker("Activity", selection: Binding(
                get: { session.section == .shows ? AppSection.shows : AppSection.sold },
                set: { section in
                    SoundFX.shared.play(.toggle)
                    withAnimation(Motion.snappy) {
                        session.section = section
                        session.lastActivity = section
                    }
                }
            )) {
                Text("Sold").tag(AppSection.sold)
                Text("Shows").tag(AppSection.shows)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            Group {
                if session.section == .shows {
                    ShowsView()
                } else {
                    SalesView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(ScreenBackground())
        .navigationTitle("Activity")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let show = library.activeShow {
                    Button {
                        if let ended = library.endShow() {
                            session.selectedShowID = ended.id
                            session.section = .shows
                            session.lastActivity = .shows
                            let review = ShowMath.combined(library.sales.filter { $0.showID == ended.id })
                            session.showBanner("Ended \(ended.name). Sold \(Money.usd(review.revenue)), made \(Money.signedUSD(review.profit)).", sound: .success)
                        }
                    } label: {
                        Label("End \(show.name)", systemImage: "stop.fill")
                    }
                } else {
                    Button {
                        SoundFX.shared.play(.press)
                        session.startShowSheet = true
                    } label: {
                        Label("Start show", systemImage: "play.fill")
                    }
                }
            }
        }
    }
}

// MARK: - Shared toolbar

/// Settings and price refresh, shown on Portfolio and Collection.
struct AppToolbar: ToolbarContent {
    var session: Session
    var library: Library

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                Task { await session.refreshAll(using: library) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.rotate, isActive: session.isRefreshing)
            }
            .disabled(session.isRefreshing || library.lots.isEmpty)
            Button {
                SoundFX.shared.play(.tap)
                session.settingsOpen = true
            } label: {
                Image(systemName: "gearshape")
            }
        }
    }
}
