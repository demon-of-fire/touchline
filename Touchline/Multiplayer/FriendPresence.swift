import Foundation

/// What the friend is doing right now, sent whenever it changes.
struct FriendStatus: Codable, Equatable {
    struct Live: Codable, Equatable {
        struct Line: Codable, Equatable, Identifiable {
            var id: UUID
            var minute: Int
            var text: String
            var isHome: Bool
            var isGoal: Bool
        }
        var fixtureId: UUID
        var homeId: UUID
        var awayId: UUID
        var competition: String
        var minute: Int
        var homeGoals: Int
        var awayGoals: Int
        var isOver: Bool
        /// The latest events, newest last.
        var lines: [Line]
    }
    var doing: String
    var live: Live?
}

struct FriendMessage: Identifiable, Equatable {
    let id = UUID()
    var isMine: Bool
    var text: String
}

extension GameState {

    /// This player's side of `FriendStatus`.
    func friendStatus(isReady: Bool, isSimulating: Bool) -> FriendStatus {
        if let session = liveMatch, currentScreen == .liveMatch,
           let fixture = season.fixtures.first(where: { $0.id == session.fixtureId }), !isAgainstFriend(fixture) {
            let now = session.soFar
            let lines = now.events.filter { $0.type.isMajorEvent || $0.type.isShotHighlight }.suffix(25).map {
                FriendStatus.Live.Line(id: $0.id, minute: $0.minute, text: $0.shortText, isHome: $0.isHomeTeam,
                                       isGoal: $0.type == .goal || $0.type == .penalty || $0.type == .ownGoal)
            }
            let live = FriendStatus.Live(fixtureId: fixture.id, homeId: fixture.homeClubId, awayId: fixture.awayClubId,
                                         competition: fixture.competition, minute: session.minutePlayed,
                                         homeGoals: now.homeGoals, awayGoals: now.awayGoals,
                                         isOver: session.isFinished, lines: Array(lines))
            return FriendStatus(doing: session.isFinished ? "At full time" : "Playing a match", live: live)
        }
        if isSimulating { return FriendStatus(doing: "Simulating ahead") }
        if isReady { return FriendStatus(doing: "Ready to continue") }
        let doing: String
        switch currentScreen {
        case .transferHub, .playerSearch, .negotiation, .playerDetail: doing = "In the transfer market"
        case .squad, .tactics: doing = "Working on the team"
        case .training: doing = "Planning training"
        case .mailbox, .news: doing = "Reading the inbox"
        case .matchDay: doing = "Picking a team for match day"
        case .liveMatch: doing = "Playing you"
        case .postMatch: doing = "Reading the full-time report"
        default: doing = "At the club"
        }
        return FriendStatus(doing: doing)
    }
}
