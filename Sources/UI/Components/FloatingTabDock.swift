import SwiftUI

/// Primary navigation tabs reachable from the bottom floating dock.
enum AppTab: String, CaseIterable, Identifiable {
    case home = "Home"
    case search = "Search"
    case youtube = "YouTube"
    case library = "Library"
    case settings = "Settings"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .home:
            return "house.fill"
        case .search:
            return "magnifyingglass"
        case .youtube:
            return "play.rectangle.fill"
        case .library:
            return "square.stack.fill"
        case .settings:
            return "gearshape.fill"
        }
    }
}

/// Floating translucent pill dock anchored in the bottom thumb-reachable zone of the 6.9-inch OLED display.
struct FloatingTabDock: View {
    @Binding var selectedTab: AppTab
    var accentColor: Color = OLEDTheme.accentDefault

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    if selectedTab != tab {
                        HapticsManager.shared.selectionTick()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            selectedTab = tab
                        }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbolName)
                            .font(.system(size: 16, weight: .semibold))
                        Text(tab.rawValue)
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? accentColor : Color.white.opacity(0.62))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isSelected ? accentColor.opacity(0.16) : .clear)
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(OLEDTheme.surfaceElevated.opacity(0.94))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                )
        )
        .padding(.horizontal, 16)
    }
}
