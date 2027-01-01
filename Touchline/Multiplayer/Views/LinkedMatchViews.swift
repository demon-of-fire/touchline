import SwiftUI

/// Play Match and Simulate Match when the other side is the friend: the
/// match starts once both have chosen the same.
struct LinkedMatchButtons: View {
    @Environment(GameState.self) private var gameState
    let match: LinkedMatch
    let fixture: Fixture

    private var isCurrent: Bool { match.fixtureId == fixture.id }
    private var mine: LinkedMatch.Choice? { isCurrent ? match.myChoice : nil }
    private var theirs: LinkedMatch.Choice? { isCurrent ? match.friendChoice : nil }

    private var status: String? {
        if !match.friendIsHere { return "Your friend is not connected." }
        switch (mine, theirs) {
        case (nil, .play?): return "Your friend is ready to play."
        case (nil, .simulate?): return "Your friend wants to simulate."
        case (.play?, .simulate?): return "Your friend wants to simulate. You both have to choose the same."
        case (.simulate?, .play?): return "Your friend wants to play. You both have to choose the same."
        case (.some, nil): return "Waiting for your friend..."
        default: return nil
        }
    }

    var body: some View {
        if let status {
            Text(status)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(hex: "FFC857"))
                .multilineTextAlignment(.center)
        }
        Button { choose(.play) } label: { Text(mine == .play ? "Ready to Play" : "Play Match") }
            .buttonStyle(.gfPrimary)
        Button { choose(.simulate) } label: { Text(mine == .simulate ? "Ready to Simulate" : "Simulate Match") }
            .buttonStyle(.gfOutline)
    }

    /// A second tap takes the choice back.
    private func choose(_ choice: LinkedMatch.Choice) {
        match.choose(mine == choice ? nil : choice, fixtureId: fixture.id)
    }
}

/// What the friend is doing during the match.
struct LinkedMatchStatus: View {
    @Environment(GameState.self) private var gameState
    let match: LinkedMatch

    private var text: String? {
        if !match.friendIsHere { return "Your friend lost connection. The match waits for them." }
        if match.friendStop != nil, match.myStop == nil { return "Your friend is making changes..." }
        if match.wantsSkip { return "Waiting for your friend to skip to full time too." }
        if match.friendWantsSkip { return "Your friend wants to skip to full time." }
        return nil
    }

    var body: some View {
        if let text {
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(hex: "FFC857"))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        if !match.friendIsHere {
            Button("Leave Match") { gameState.currentScreen = .multiplayer }
                .buttonStyle(.bordered)
                .tint(.white)
        }
    }
}

/// After a 1v1: another match with the same clubs, or back to the menu.
struct DuelEndButtons: View {
    @Environment(GameState.self) private var gameState
    let match: MatchCoordinator

    var body: some View {
        if match.opponentReady, !match.iAmReady {
            Text("Your friend wants to play again.")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(hex: "FFC857"))
        }
        Button { match.setReady() } label: { Text(match.iAmReady ? "Waiting for your friend..." : "Play Again") }
            .buttonStyle(.gfPrimary)
            .disabled(match.iAmReady || match.room.opponentName == nil)
        Button { gameState.currentScreen = .multiplayer } label: { Text("Leave") }
            .buttonStyle(.gfOutline)
    }
}

/// Home during a 1v1, which has no career around it.
struct DuelHomeView: View {
    @Environment(GameState.self) private var gameState

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("1v1 Match").font(.gfDisplay(28)).foregroundStyle(.white)
            Button("Back to the Match") {
                gameState.currentScreen = gameState.activeMatchFixture?.isPlayed == true ? .postMatch
                    : gameState.linkedMatch?.isUnderway == true ? .liveMatch : .matchDay
            }
            .buttonStyle(.gfPrimary)
            Button("Leave") { gameState.currentScreen = .multiplayer }
                .buttonStyle(.gfOutline)
            Spacer()
        }
        .padding(.horizontal, 24)
        .stadiumBackground()
    }
}
