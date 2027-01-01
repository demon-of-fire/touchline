import Foundation
import Observation

/// One side of a match between the two players, as its manager sends it out.
struct MatchSide: Codable {
    var club: Club
    var coaching: Double
    var attack: Double
    var defence: Double
    var marking: MarkingOrder?
    var autoSubs: MatchSettings.AutoSubTiming
    var autoSubAggression: MatchSettings.AutoSubAggression
}

/// The match as it stands after each minute, from the host's device.
struct MatchFrame: Codable {
    var fixtureId: UUID
    var paused: MatchEngine.PausedMatch
    var result: MatchResult?
    var home: Club?
    var away: Club?
    /// Why each player has the match stopped; nil when they are ready.
    var hostStop: String?
    var guestStop: String?
    /// The guest's last orders the host has used.
    var guestOrders: Int
    var speed: MatchSettings.Speed
}

enum MatchMessage: Codable {
    case choose(fixtureId: UUID, choice: LinkedMatch.Choice?, side: MatchSide?)
    case frame(MatchFrame)
    case stop(reason: String)
    case ready(tactics: Tactics, marking: MarkingOrder?, orders: Int)
    case speed(MatchSettings.Speed)
    case skip(Bool)
    /// The host has no match running, after its app was closed.
    case noMatch
}

/// A match between the two players on the ordinary match screens. The
/// host's device runs the engine; both see every minute, either can stop
/// play, and each makes their own changes.
@Observable
@MainActor
final class LinkedMatch {

    enum Choice: String, Codable { case play, simulate }

    private(set) var fixtureId: UUID?
    private(set) var myChoice: Choice?
    private(set) var friendChoice: Choice?
    /// Goes up with every frame, so the match screen knows to draw it.
    private(set) var revision = 0
    private(set) var myStop: String?
    private(set) var friendStop: String?
    private(set) var wantsSkip = false
    private(set) var friendWantsSkip = false
    private(set) var isUnderway = false
    private(set) var friendIsHere = true

    @ObservationIgnored private weak var gameState: GameState?
    @ObservationIgnored private let isHost: () -> Bool
    @ObservationIgnored private let send: (MatchMessage) -> Void
    @ObservationIgnored private var friendSide: MatchSide?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// Seconds: the friend's device needs time to draw each minute.
    @ObservationIgnored var shortestMinute = 0.25
    /// Repeated when the friend comes back, in case they missed it.
    @ObservationIgnored private var lastFrame: MatchFrame?
    @ObservationIgnored private var orders = 0
    @ObservationIgnored private var friendOrders = 0

    init(gameState: GameState, isHost: @escaping () -> Bool, send: @escaping (MatchMessage) -> Void) {
        self.gameState = gameState
        self.isHost = isHost
        self.send = send
    }

    var isRunning: Bool { isUnderway && myStop == nil && friendStop == nil && friendIsHere }

    /// Takes part in this fixture, including the full-time screen.
    func covers(_ fixture: Fixture?) -> Bool { fixture != nil && fixture?.id == fixtureId && (isUnderway || myChoice != nil) }

    // MARK: - Before kick-off

    /// Both have to choose the same: to play it or to simulate it.
    func choose(_ choice: Choice?, fixtureId id: UUID) {
        guard !isUnderway, let gs = gameState else { return }
        prepare(for: id)
        myChoice = choice
        if choice != nil { gs.applyTeamTalkIfNeeded() }
        send(.choose(fixtureId: id, choice: choice, side: choice == nil ? nil : gs.matchSide(fixtureId: id)))
        kickOffIfAgreed()
    }

    private func prepare(for id: UUID) {
        guard fixtureId != id else { return }
        ticker?.cancel()
        fixtureId = id
        myChoice = nil; friendChoice = nil; friendSide = nil
        myStop = nil; friendStop = nil
        wantsSkip = false; friendWantsSkip = false
        isUnderway = false
        orders = 0; friendOrders = 0
        lastFrame = nil
    }

    private func kickOffIfAgreed() {
        guard isHost(), !isUnderway, let gs = gameState, let id = fixtureId, let choice = myChoice,
              choice == friendChoice, let side = friendSide, gs.beginMatch(fixtureId: id, against: side) else { return }
        isUnderway = true
        gs.activeMatchFixtureId = id
        if choice == .simulate {
            gs.playOutLiveMatch()
        } else {
            gs.currentScreen = .liveMatch
        }
        publish()
        run()
    }

    // MARK: - During the match

    func stop(_ reason: String) {
        guard isUnderway, myStop == nil else { return }
        myStop = reason
        if isHost() { ticker?.cancel(); publish() } else { send(.stop(reason: reason)) }
    }

    /// This player has made their changes and is ready to go on.
    func carryOn() {
        guard isUnderway, myStop != nil, let gs = gameState, let club = gs.userClub else { return }
        myStop = nil
        if isHost() {
            publish()
            run()
        } else {
            orders += 1
            let fixture = gs.season.fixtures.first { $0.id == fixtureId }
            send(.ready(tactics: club.tactics, marking: fixture.flatMap { gs.markingOrder(for: $0) }, orders: orders))
        }
    }

    func setSpeed(_ speed: MatchSettings.Speed) {
        gameState?.matchSettings.speed = speed
        send(.speed(speed))
        if isHost() { run() }
    }

    /// Goes straight to full time once both have asked for it.
    func toggleSkip() {
        guard isUnderway else { return }
        wantsSkip.toggle()
        send(.skip(wantsSkip))
        skipIfAgreed()
    }

    private func skipIfAgreed() {
        guard isHost(), wantsSkip, friendWantsSkip, let gs = gameState, gs.liveMatch?.isFinished == false else { return }
        ticker?.cancel()
        gs.playOutLiveMatch()
        publish()
    }

    private func run() {
        ticker?.cancel()
        guard isHost(), isRunning, gameState?.liveMatch?.isFinished == false else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                let wait = max(self?.shortestMinute ?? 0.25, self?.gameState?.matchSettings.speed.tickInterval ?? 1)
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self, self.isRunning else { return }
                self.playMinute()
            }
        }
    }

    private func playMinute() {
        guard let gs = gameState, let session = gs.liveMatch, !session.isFinished else { return }
        let minute = session.minutePlayed + 1
        if gs.advanceLiveMatch(through: minute), let now = gs.liveMatch {
            if let reason = now.paused.stopReason, let hurt = now.paused.injuredUserPlayerId {
                if gs.userClub?.player(withId: hurt) != nil { myStop = reason } else { friendStop = reason }
            } else if minute == 45 {
                myStop = "HALF-TIME"
                friendStop = "HALF-TIME"
            }
        }
        publish()
    }

    /// Sends the match as it stands and shows it here.
    private func publish() {
        guard let gs = gameState, let session = gs.liveMatch else { return }
        let done = session.finished
        let frame = MatchFrame(fixtureId: session.fixtureId, paused: session.paused, result: done?.result,
                               home: done?.home, away: done?.away, hostStop: myStop, guestStop: friendStop,
                               guestOrders: friendOrders, speed: gs.matchSettings.speed)
        lastFrame = frame
        send(.frame(frame))
        finishIfOver()
        revision += 1
    }

    private func finishIfOver() {
        guard let gs = gameState, let id = fixtureId, gs.liveMatch?.isFinished == true else { return }
        ticker?.cancel()
        isUnderway = false
        myStop = nil; friendStop = nil
        gs.simulateFixture(id: id)
        gs.finishMatchweekAfterUserMatch()
        // Followed live, the match screen shows full time first.
        if gs.currentScreen != .liveMatch { gs.currentScreen = .postMatch }
    }

    /// The match is over and read: ready for the next one.
    func close() {
        ticker?.cancel()
        fixtureId = nil
        myChoice = nil
        friendChoice = nil
        isUnderway = false
    }

    // MARK: - The other device

    func friend(isHere: Bool) {
        friendIsHere = isHere
        guard isHere else { ticker?.cancel(); return }
        if isHost() {
            if isUnderway {
                publish()
                run()
            } else if let lastFrame {
                send(.frame(lastFrame))
            } else {
                send(.noMatch)
            }
        }
        if !isUnderway, let id = fixtureId, let myChoice, let gs = gameState,
           gs.season.fixtures.first(where: { $0.id == id })?.isPlayed == false {
            send(.choose(fixtureId: id, choice: myChoice, side: gs.matchSide(fixtureId: id)))
        }
    }

    func receive(_ message: MatchMessage) {
        guard let gs = gameState else { return }
        switch message {
        case .choose(let id, let choice, let side):
            guard !isUnderway, gs.season.fixtures.first(where: { $0.id == id })?.isPlayed == false else { return }
            prepare(for: id)
            friendChoice = choice
            friendSide = side
            kickOffIfAgreed()
        case .frame(let frame):
            if !isHost() { show(frame) }
        case .stop(let reason):
            guard isHost(), isUnderway else { return }
            friendStop = reason
            ticker?.cancel()
            publish()
        case .ready(let tactics, let marking, let number):
            guard isHost(), isUnderway, let friend = gs.matchFriendId else { return }
            gs.setFriendOrders(tactics, marking: marking, clubId: friend)
            friendOrders = number
            friendStop = nil
            publish()
            run()
        case .speed(let speed):
            gs.matchSettings.speed = speed
            if isHost() { run() }
        case .skip(let wants):
            friendWantsSkip = wants
            skipIfAgreed()
        case .noMatch:
            guard !isHost(), isUnderway else { return }
            // Their app was closed during the match, so it starts again.
            isUnderway = false
            myChoice = nil
            friendChoice = nil
            gs.liveMatch = nil
            gs.currentScreen = .matchDay
        }
    }

    private func show(_ frame: MatchFrame) {
        guard let gs = gameState, gs.season.fixtures.first(where: { $0.id == frame.fixtureId })?.isPlayed == false else { return }
        prepare(for: frame.fixtureId)
        if !isUnderway {
            guard gs.beginLiveMatch(fixtureId: frame.fixtureId) else { return }
            isUnderway = true
            gs.activeMatchFixtureId = frame.fixtureId
            if frame.result == nil { gs.currentScreen = .liveMatch }
        }
        gs.matchSettings.speed = frame.speed
        friendStop = frame.hostStop
        // Until the host has this player's last orders, an older frame must
        // not stop the match again or undo the changes. A stop shows the men
        // on the pitch once, then leaves the line-up to the manager.
        let isCurrent = frame.guestOrders == orders
        let wasStopped = myStop != nil
        if isCurrent, let reason = frame.guestStop { myStop = reason }
        if frame.result != nil { myStop = nil }
        gs.show(frame, syncsLineup: isCurrent && !wasStopped)
        finishIfOver()
        revision += 1
    }
}

extension GameState {

    /// The friend's club in the match at hand: a 1v1 or a shared world.
    var matchFriendId: UUID? { duelFriendId ?? sharedOpponentId }

    func isAgainstFriend(_ fixture: Fixture) -> Bool {
        guard let userClubId, let matchFriendId else { return false }
        return fixture.involves(clubId: userClubId) && fixture.involves(clubId: matchFriendId)
    }

    /// This player's side for a match, prepared as for any other.
    func matchSide(fixtureId: UUID) -> MatchSide? {
        guard let uid = userClubId, let fixture = season.fixtures.first(where: { $0.id == fixtureId }),
              let h = clubs.firstIndex(where: { $0.id == fixture.homeClubId }),
              let a = clubs.firstIndex(where: { $0.id == fixture.awayClubId }) else { return nil }
        let p = prepareMatch(fixture, homeIdx: h, awayIdx: a)
        let isHome = fixture.homeClubId == uid
        return MatchSide(club: isHome ? p.home : p.away,
                         coaching: isHome ? p.config.homeCoachingMultiplier : p.config.awayCoachingMultiplier,
                         attack: isHome ? p.config.homeAttackCoaching : p.config.awayAttackCoaching,
                         defence: isHome ? p.config.homeDefenceCoaching : p.config.awayDefenceCoaching,
                         marking: markingOrder(for: fixture),
                         autoSubs: matchSettings.autoSubTiming, autoSubAggression: matchSettings.autoSubAggression)
    }

    /// Kicks off against the friend's own side and orders.
    func beginMatch(fixtureId: UUID, against side: MatchSide) -> Bool {
        guard let i = clubs.firstIndex(where: { $0.id == side.club.id }) else { return false }
        clubs[i] = side.club
        clubs[i].isUserClub = false
        guard beginLiveMatch(fixtureId: fixtureId), var session = liveMatch else { return false }
        session.config.friendClubId = side.club.id
        session.config.friendAutoSubs = side.autoSubs
        session.config.friendAutoSubAggression = side.autoSubAggression
        session.config.friendMarking = side.marking
        session.config.pauseForUserDecisions = true
        if session.home.id == side.club.id {
            session.config.homeCoachingMultiplier = side.coaching
            session.config.homeAttackCoaching = side.attack
            session.config.homeDefenceCoaching = side.defence
        } else {
            session.config.awayCoachingMultiplier = side.coaching
            session.config.awayAttackCoaching = side.attack
            session.config.awayDefenceCoaching = side.defence
        }
        liveMatch = session
        return true
    }

    func setFriendOrders(_ tactics: Tactics, marking: MarkingOrder?, clubId: UUID) {
        guard var session = liveMatch else { return }
        if session.home.id == clubId { session.home.tactics = tactics } else { session.away.tactics = tactics }
        session.config.friendMarking = marking
        liveMatch = session
    }

    /// Plays the rest of the live match at once, with both sides' orders.
    func playOutLiveMatch() {
        guard var session = liveMatch, session.finished == nil else { return }
        if let club = userClub {
            if session.home.id == club.id { session.home.tactics = club.tactics } else { session.away.tactics = club.tactics }
        }
        var config = session.config
        config.pauseForUserDecisions = false
        config.unattended = true
        var home = session.home, away = session.away
        let result = MatchEngine.resume(session.paused, home: &home, away: &away, config: config)
        session.finished = LiveMatchSession.Finished(result: result, home: home, away: away)
        liveMatch = session
    }

    /// Shows a minute played on the host's device.
    func show(_ frame: MatchFrame, syncsLineup: Bool) {
        guard var session = liveMatch, session.fixtureId == frame.fixtureId else { return }
        session.paused = frame.paused
        if let result = frame.result, let home = frame.home, let away = frame.away {
            session.finished = LiveMatchSession.Finished(result: result, home: home, away: away)
            if home.id == userClubId { session.finished?.home.isUserClub = true; session.finished?.away.isUserClub = false }
            if away.id == userClubId { session.finished?.away.isUserClub = true; session.finished?.home.isUserClub = false }
        }
        liveMatch = session
        if syncsLineup { syncUserLineupToPitch() }
    }
}
