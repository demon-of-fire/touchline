import Foundation
import Observation

/// A 1v1: each player picks a club, then they meet on the ordinary match
/// day, match and full-time screens.
@Observable
@MainActor
public final class MatchCoordinator {

    /// The clubs to pick from, once loaded.
    private(set) var clubs: [Club] = []
    private(set) var myClub: Club?
    private(set) var opponentClub: Club?
    private(set) var opponentReady = false
    private(set) var iAmReady = false
    /// The match has been set up; both are on the match day screen or later.
    private(set) var hasStarted = false

    let room: RoomManager
    @ObservationIgnored private weak var gameState: GameState?
    @ObservationIgnored private var world: GameState?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var games = 0
    @ObservationIgnored private var nextFixture: UUID?

    init(room: RoomManager, gameState: GameState) {
        self.room = room
        self.gameState = gameState
        gameState.linkedMatch = LinkedMatch(gameState: gameState, isHost: { room.role == .host }) { message in
            if let data = WorldSync.encode(message) { room.send(.match(data: data)) }
        }
        listener = Task { [weak self] in
            let fresh = await Task.detached(priority: .userInitiated) { GameState.makeFreshWorld() }.value
            self?.world = fresh
            self?.clubs = fresh.clubs
            guard let stream = self?.room.messages else { return }
            for await message in stream { self?.handle(message) }
        }
    }

    /// Ids are made up on each device, so the whole club is sent.
    func selectClub(_ picked: Club) {
        var club = picked
        club.ensureTacticalIntegrity()
        guard let data = try? JSONEncoder().encode(club) else { return }
        myClub = club
        room.send(.clubSelected(clubId: club.id, clubName: club.name, clubShortName: club.shortName, clubJSON: data))
    }

    /// Ready to play, or to play again.
    func setReady() {
        guard myClub != nil, !iAmReady else { return }
        iAmReady = true
        room.send(.ready)
        startIfReady()
    }

    private func startIfReady() {
        guard iAmReady, opponentReady else { return }
        if room.role == .host {
            let id = UUID()
            room.send(.duelReady(fixtureId: id))
            start(id)
        } else if let nextFixture {
            start(nextFixture)
        }
    }

    private func start(_ fixtureId: UUID) {
        guard let gs = gameState, let world, let mine = myClub, var theirs = opponentClub else { return }
        theirs.isUserClub = false
        let match = world.makeSnapshot()
        match.gameMode = .manageClub
        match.manager = gs.manager
        match.clubs.append(theirs)
        // The host is at home first, then they take it in turns.
        let hostAtHome = games % 2 == 0
        let meAtHome = (room.role == .host) == hostAtHome
        match.season.fixtures = [Fixture(id: fixtureId, homeClubId: meAtHome ? mine.id : theirs.id,
                                         awayClubId: meAtHome ? theirs.id : mine.id, matchWeek: 1,
                                         date: match.season.currentDate, competition: "1v1 Match")]
        match.takeOverExistingClub(clubId: mine.id)
        match.beginCareer(challenge: nil, ironman: false)
        match.news = []
        games += 1
        iAmReady = false
        opponentReady = false
        nextFixture = nil
        gs.linkedMatch?.close()
        gs.openDuel(match, friend: theirs.id)
        hasStarted = true
    }

    func leave() {
        listener?.cancel()
        room.disconnect()
        let gs = gameState
        Task { await gs?.closeDuel() }
    }

    private func handle(_ message: MultiplayerMessage) {
        switch message {
        case .clubSelected(_, _, _, let data):
            opponentClub = try? JSONDecoder().decode(Club.self, from: data)
        case .ready:
            opponentReady = true
            startIfReady()
        case .duelReady(let id):
            nextFixture = id
            startIfReady()
        case .match(let data):
            if let message = WorldSync.decode(MatchMessage.self, from: data) { gameState?.linkedMatch?.receive(message) }
        case .opponentJoined:
            // They may have missed the pick while they were away.
            if let myClub, !hasStarted { selectClub(myClub) }
            gameState?.linkedMatch?.friend(isHere: true)
        case .opponentLeft:
            gameState?.linkedMatch?.friend(isHere: false)
        default:
            break
        }
    }
}
