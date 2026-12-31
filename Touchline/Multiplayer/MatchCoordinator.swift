import Foundation
import Observation

@Observable
public final class MatchCoordinator {

    public enum Phase: Equatable {
        case pickingClubs
        case waitingForOpponent
        case countdown
        case playing
        case paused(String)
        case finished
    }

    public private(set) var phase: Phase = .pickingClubs
    public private(set) var myClub: Club?
    public private(set) var opponentClub: Club?
    public private(set) var opponentClubName: String?
    public private(set) var opponentClubShortName: String?
    public private(set) var opponentReady = false
    public private(set) var iAmReady = false

    // Match state (visible to the view).
    public private(set) var currentMinute: Int = 0
    public private(set) var matchEvents: [MatchEvent] = []
    public private(set) var latestSnapshot: MatchResult?
    public private(set) var matchResult: MatchResult?

    public let room: RoomManager
    public let role: PlayerRole
    public var matchSpeed: MatchSettings.Speed = .normal

    // Host-only: the live engine state.
    private var homeClub: Club?
    private var awayClub: Club?
    private var paused: MatchEngine.PausedMatch?
    private var config: MatchEngine.SimulationConfig?
    private var pendingGuestTactics: Tactics?
    private var ticker: Task<Void, Never>?
    private var listenerTask: Task<Void, Never>?

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(room: RoomManager, role: PlayerRole) {
        self.room = room
        self.role = role
        startListening()
    }

    deinit {
        ticker?.cancel()
        listenerTask?.cancel()
    }

    // MARK: - Club Selection

    /// Club ids are made up on each device, so the whole club is sent.
    public func selectClub(_ picked: Club) {
        var club = picked
        club.isUserClub = true
        club.ensureTacticalIntegrity()
        guard let data = try? encoder.encode(club) else { return }
        myClub = club
        room.send(.clubSelected(clubId: club.id,
                                clubName: club.name,
                                clubShortName: club.shortName,
                                clubJSON: data))
    }

    public func setReady() {
        iAmReady = true
        room.send(.ready)
        checkBothReady()
    }

    // MARK: - Host Match Control

    public func startMatch() {
        guard role == .host,
              let mine = myClub,
              var away = opponentClub else { return }

        var home = mine
        let seed = UInt64.random(in: 0...UInt64.max)

        var cfg = MatchEngine.SimulationConfig(
            neutralVenue: true,
            matchWeek: 1,
            competition: "Friendly (1v1)",
            date: currentDateString(),
            isKnockout: false
        )
        cfg.pauseForUserDecisions = true
        cfg.userClubId = home.id
        cfg.narrate = true

        homeClub = home
        awayClub = away
        config = cfg

        room.send(.matchSetup(homeClubId: home.id,
                               awayClubId: away.id,
                               seed: seed))

        guard let kickoff = MatchEngine.kickOff(home: &home, away: &away, config: cfg) else { return }
        paused = kickoff
        homeClub = home
        awayClub = away
        phase = .playing
        sendSnapshot()
        startTicker()
    }

    public func simulateFullMatch() {
        guard role == .host else { return }

        if paused == nil {
            guard let mine = myClub,
                  var away = opponentClub else { return }
            var home = mine
            var cfg = MatchEngine.SimulationConfig(
                neutralVenue: true, matchWeek: 1,
                competition: "Friendly (1v1)", date: currentDateString(),
                isKnockout: false)
            cfg.narrate = true
            homeClub = home
            awayClub = away
            config = cfg
            guard let kickoff = MatchEngine.kickOff(home: &home, away: &away, config: cfg) else { return }
            paused = kickoff
            homeClub = home
            awayClub = away
        }

        guard var p = paused, var home = homeClub, var away = awayClub, let cfg = config else { return }
        ticker?.cancel()
        let result = MatchEngine.resume(p, home: &home, away: &away, config: cfg)
        homeClub = home
        awayClub = away
        self.paused = nil
        matchResult = result
        matchEvents = result.events
        latestSnapshot = result
        currentMinute = 90
        phase = .finished
        if let data = try? encoder.encode(result) {
            room.send(.matchFinished(resultJSON: data))
        }
    }

    public func pauseMatch(reason: String = "Manager's call") {
        guard role == .host else { return }
        ticker?.cancel()
        phase = .paused(reason)
        room.send(.matchPaused(reason: reason))
    }

    public func resumeMatch() {
        guard role == .host else { return }
        phase = .playing
        room.send(.matchResumed)
        startTicker()
    }

    /// Host applies their own tactical changes (formation, mentality, subs).
    public func applyHostTactics(_ tactics: Tactics) {
        guard role == .host else { return }
        homeClub?.tactics = tactics
        myClub?.tactics = tactics
    }

    /// Guest submits tactical changes.
    public func submitGuestTactics(_ tactics: Tactics) {
        guard role == .guest else { return }
        do {
            let data = try encoder.encode(tactics)
            myClub?.tactics = tactics
            room.send(.tacticsUpdate(tacticsJSON: data))
        } catch {}
    }

    // MARK: - Ticker (Host)

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, case .playing = self.phase else { return }
                let interval = self.matchSpeed.tickInterval
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await MainActor.run { self.advanceMinute() }
            }
        }
    }

    @MainActor
    private func advanceMinute() {
        guard role == .host,
              var paused = paused,
              var home = homeClub,
              var away = awayClub,
              let cfg = config else { return }

        // Apply guest tactics before simulating this minute.
        if let guestTactics = pendingGuestTactics {
            away.tactics = guestTactics
            pendingGuestTactics = nil
        }

        let nextMinute = paused.minute + 1
        let (result, nextPaused) = MatchEngine.play(paused, until: nextMinute,
                                                     home: &home, away: &away,
                                                     config: cfg)

        homeClub = home
        awayClub = away
        currentMinute = nextMinute

        if let np = nextPaused {
            self.paused = np
            let newEvents = np.snapshot.events.suffix(from: matchEvents.count)
            matchEvents = np.snapshot.events
            latestSnapshot = np.snapshot
            sendMinute(minute: nextMinute, events: Array(newEvents), snapshot: np.snapshot)

            if let stopReason = np.stopReason {
                pauseMatch(reason: stopReason)
            }
        } else {
            // Match finished.
            self.paused = nil
            matchResult = result
            matchEvents = result.events
            latestSnapshot = result
            phase = .finished
            ticker?.cancel()
            if let data = try? encoder.encode(result) {
                room.send(.matchFinished(resultJSON: data))
            }
        }
    }

    private func sendSnapshot() {
        guard let p = paused else { return }
        sendMinute(minute: p.minute, events: [], snapshot: p.snapshot)
    }

    private func sendMinute(minute: Int, events: [MatchEvent], snapshot: MatchResult) {
        guard let evData = try? encoder.encode(events),
              let snapData = try? encoder.encode(snapshot) else { return }
        room.send(.matchMinute(minute: minute, eventsJSON: evData, snapshotJSON: snapData))
    }

    // MARK: - Message Listener

    private func startListening() {
        listenerTask = Task { [weak self] in
            guard let self else { return }
            for await msg in self.room.messages {
                await MainActor.run { self.handleMessage(msg) }
            }
        }
    }

    @MainActor
    private func handleMessage(_ msg: MultiplayerMessage) {
        switch msg {
        case .clubSelected(_, let name, let short, let clubJSON):
            opponentClub = try? decoder.decode(Club.self, from: clubJSON)
            opponentClub?.isUserClub = false
            opponentClubName = name
            opponentClubShortName = short

        case .ready:
            opponentReady = true
            checkBothReady()

        case .matchSetup(_, _, _):
            // Guest: host started the match. We just display what the host sends.
            if role == .guest {
                phase = .playing
            }

        case .matchMinute(let minute, let eventsJSON, let snapshotJSON):
            if role == .guest {
                currentMinute = minute
                if let events = try? decoder.decode([MatchEvent].self, from: eventsJSON) {
                    matchEvents.append(contentsOf: events)
                }
                if let snapshot = try? decoder.decode(MatchResult.self, from: snapshotJSON) {
                    latestSnapshot = snapshot
                }
            }

        case .matchPaused(let reason):
            if role == .guest {
                phase = .paused(reason)
            }

        case .matchResumed:
            if role == .guest {
                phase = .playing
            }

        case .matchFinished(let resultJSON):
            if role == .guest {
                if let result = try? decoder.decode(MatchResult.self, from: resultJSON) {
                    matchResult = result
                    latestSnapshot = result
                    matchEvents = result.events
                }
                phase = .finished
            }

        case .tacticsUpdate(let tacticsJSON):
            if role == .host {
                pendingGuestTactics = try? decoder.decode(Tactics.self, from: tacticsJSON)
            }

        case .opponentLeft:
            if case .playing = phase {
                pauseMatch(reason: "Opponent disconnected")
            }

        default:
            break
        }
    }

    private func checkBothReady() {
        guard iAmReady && opponentReady else { return }
        phase = .waitingForOpponent
        // Host starts the match once both are ready; actual start happens
        // when the view calls startMatch().
    }

    private func currentDateString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}
