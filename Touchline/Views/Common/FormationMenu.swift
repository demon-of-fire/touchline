import SwiftUI

/// "4-3-3 ▾": changes the formation, on the Squad screen and before a match.
struct FormationMenu: View {
    @Environment(GameState.self) private var gameState

    var body: some View {
        let current = gameState.userClub?.tactics.formation ?? .f442
        Menu {
            ForEach(FormationPreset.allCases) { formation in
                Button(formation.rawValue) {
                    guard let idx = gameState.clubs.firstIndex(where: { $0.isUserClub }) else { return }
                    gameState.clubs[idx].tactics.formation = formation
                    // Your eleven, rearranged for the new shape.
                    gameState.clubs[idx].fitLineupToFormation(repair: gameState.liveMatch == nil)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(current.rawValue).font(.gfLabel(13))
                Image(systemName: "arrowtriangle.down.fill").accessibilityHidden(true).font(.system(size: 7))
            }
            .foregroundStyle(Color.gfNight)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(Color.white))
        }
        .accessibilityLabel("Formation \(current.rawValue). Change formation")
    }
}
