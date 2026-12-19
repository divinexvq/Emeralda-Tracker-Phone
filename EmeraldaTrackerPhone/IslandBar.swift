import SwiftUI
import UIKit

enum IslandItem: String, CaseIterable, Identifiable {
    case portfolio, inventory, photo, research, more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .portfolio: "Portfolio"
        case .inventory: "Inventory"
        case .photo: "Photo ID"
        case .research: "Research"
        case .more: "MORE"
        }
    }

    var symbol: String {
        switch self {
        case .portfolio: "chart.line.uptrend.xyaxis"
        case .inventory: "square.stack.3d.up"
        case .photo: "camera"
        case .research: "magnifyingglass"
        case .more: "ellipsis"
        }
    }

    var section: AppSection? {
        switch self {
        case .portfolio: .portfolio
        case .inventory: .inventory
        case .photo: .photo
        case .research: .research
        case .more: nil
        }
    }
}

struct IslandBar: View {
    @Environment(Session.self) private var session
    @Binding var expanded: Bool
    @Binding var moreOpen: Bool

    private let logoSize: CGFloat = 58
    private let barWidth: CGFloat = 360
    private static let logoImage = UIImage(named: "EmeraldaEmporium")

    private var selected: IslandItem {
        if moreOpen { return .more }
        switch session.section {
        case .portfolio: return .portfolio
        case .inventory: return .inventory
        case .photo: return .photo
        case .research: return .research
        case .sold, .shows: return .more
        }
    }

    var body: some View {
        ZStack {
            logoButton
                .disabled(expanded)
                .allowsHitTesting(!expanded)

            if expanded {
                tabRow
            }
        }
        .frame(width: expanded ? barWidth : logoSize, height: logoSize)
        .contentShape(Capsule())
        .zIndex(100)
        .animation(.spring(response: 0.42, dampingFraction: 0.84), value: expanded)
    }

    private var logoButton: some View {
        Button(action: openMenu) {
            logo
                .frame(width: logoSize, height: logoSize)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .accessibilityLabel("Open menu")
        .accessibilityHidden(expanded)
    }

    @ViewBuilder
    private var tabRow: some View {
        let tabs = HStack(spacing: 0) {
            ForEach(IslandItem.allCases) { item in
                islandTab(item)
            }
        }
        .frame(width: barWidth, height: logoSize)
        .contentShape(Capsule())
        .clipShape(Capsule())

        if #available(iOS 26.0, *) {
            tabs.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            tabs
                .background(.ultraThinMaterial, in: Capsule())
        }
    }

    private func islandTab(_ item: IslandItem) -> some View {
        let on = selected == item
        return Button {
            choose(item)
        } label: {
            Image(systemName: item.symbol)
                .font(.system(size: 20, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(maxHeight: .infinity)
                .background {
                    if on {
                        Capsule()
                            .fill(Color.white.opacity(0.22))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder
    private var logo: some View {
        if let ui = Self.logoImage {
            Image(uiImage: ui)
                .resizable()
                .scaledToFill()
        } else {
            Circle().fill(Theme.gold)
        }
    }

    private func openMenu() {
        SoundFX.shared.play(.whoosh)
        withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
            expanded = true
        }
    }

    private func choose(_ item: IslandItem) {
        SoundFX.shared.play(.select)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
            if item == .more {
                session.rememberMoreOrigin()
                moreOpen = true
            } else if let section = item.section {
                moreOpen = false
                session.section = section
                session.selectedLotID = nil
                session.selectedCardID = nil
                session.selectedSaleID = nil
            }
        }
    }
}
