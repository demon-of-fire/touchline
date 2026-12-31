import Foundation
import Observation
import SwiftUI

@Observable
public final class WorldCoordinator {

    public enum Phase {
        case lobby
        case pickingClubs
        case syncing
        case myTurn
        case waitingForOpponent
        case seasonOver
    }

    public private(set) var phase: Phase = .lobby
    public private(set) var opponentClubId: UUID?
    public private(set) var opponentClubName: String?
    public private(set) var currentDate: String = ""
    public private(set) var statusMessage: String = ""
    public var errorMessage: String?

    public let room: RoomManager
    private let worldSync: WorldSync
    private weak var gameState: GameState?
    private var worldId: String = ""
    private var listenTask: Task<Void, Never>?
    private var myClubChosen = false
    private var opponentClubChosen = false
    private var iAmHost: Bool { room.role == .host }

    public init(room: RoomManager, gameState: GameState) {
        self.room = room
        self.worldSync = WorldSync(room: room)
        self.gameState = gameState
    }

    deinit {
        listenTask?.cancel()
    }

    // MARK: - Lifecycle

    public func start() {
        listenTask = Task { [weak self] in
            guard let self, let stream = self.room.messages else { return }
            for await message in stream {
                await MainActor.run { self.handle(message) }
            }
        }
    }

    // MARK: - Setup Actions

    public func selectClub(_ clubId: UUID) {
        guard let gs = gameState else { return }
        gs.userClubId = clubId
        myClubChosen = true
        worldSync.sendClubSelected(clubId: clubId)
        checkBothReady()
    }

    public func uploadWorld() async {
        guard let gs = gameState else { return }
        phase = .syncing
        statusMessage = "Uploading save..."
        worldId = UUID().uuidString
        do {
            try await worldSync.upload(gameState: gs, worldId: worldId)
            worldSync.sendWorldReady(worldId: worldId)
            phase = .pickingClubs
            statusMessage = "Pick your club."
        } catch {
            errorMessage = "Upload failed: \(error.localizedDescription)"
            phase = .lobby
        }
    }

    public func downloadWorld() async {
        guard !worldId.isEmpty else {
            statusMessage = "Waiting for host to upload world..."
            return
        }
        phase = .syncing
        statusMessage = "Downloading save..."
        do {
            let downloaded = try await worldSync.download(worldId: worldId)
            await MainActor.run {
                applyDownloadedState(downloaded)
                phase = .pickingClubs
                statusMessage = "Pick your club."
            }
        } catch {
            errorMessage = "Download failed: \(error.localizedDescription)"
            phase = .lobby
        }
    }

    // MARK: - Game Flow (called by the normal dashboard/match flow)

    /// Whether the user can advance the calendar right now.
    public var canAdvance: Bool {
        phase == .myTurn
    }

    /// Called by the dashboard's Continue flow instead of the normal advanceCalendarOneDay.
    /// Returns the CalendarStep so the dashboard can react normally.
    public func advanceOneDay() -> GameState.CalendarStep? {
        guard phase == .myTurn, let gs = gameState else { return nil }
        let step = gs.advanceCalendarOneDay()
        let results = collectDayResults(gs)
        worldSync.sendDayResult(results)

        switch step {
        case .advanced(let date):
            currentDate = date
        case .matchDay:
            currentDate = gs.season.currentDate
        case .seasonOver:
            phase = .seasonOver
            statusMessage = "Season complete."
        }
        return step
    }

    /// Called after advanceCalendar/advanceToMatchOrDeadline when the user
    /// finishes their turn without hitting a match day.
    public func passTurn() {
        let results = collectDayResults(gameState!)
        worldSync.sendDayResult(results)
        worldSync.sendTurnPassed()
        phase = .waitingForOpponent
        statusMessage = "Waiting for \(opponentClubName ?? "opponent")..."
    }

    /// Called when the user finishes a match (played or simulated).
    public func finishedMatch() {
        guard let gs = gameState else { return }
        gs.finishMatchweekAfterUserMatch()
        let results = collectDayResults(gs)
        worldSync.sendDayResult(results)
        worldSync.sendTurnPassed()
        phase = .waitingForOpponent
        currentDate = gs.season.currentDate
        statusMessage = "Waiting for \(opponentClubName ?? "opponent")..."
    }

    // MARK: - Message Handling

    private func handle(_ message: MultiplayerMessage) {
        switch message {
        case .worldReady(let id):
            worldId = id
            if !iAmHost {
                Task { await downloadWorld() }
            }

        case .worldClubSelected(let clubId):
            opponentClubId = clubId
            if let gs = gameState, let club = gs.clubs.first(where: { $0.id == clubId }) {
                opponentClubName = club.name
            }
            opponentClubChosen = true
            checkBothReady()

        case .dayResult(let dayJSON):
            if let results = worldSync.decodeDayResult(from: dayJSON) {
                applyDayResults(results)
            }

        case .turnPassed:
            phase = .myTurn
            if let gs = gameState {
                currentDate = gs.season.currentDate
            }
            statusMessage = ""

        case .opponentLeft:
            statusMessage = "Opponent disconnected."
            errorMessage = "Your opponent left the game."

        default:
            break
        }
    }

    // MARK: - Sync Helpers

    private func checkBothReady() {
        guard myClubChosen, opponentClubChosen else { return }
        if iAmHost {
            phase = .myTurn
        } else {
            phase = .waitingForOpponent
            statusMessage = "Waiting for \(opponentClubName ?? "opponent")..."
        }
        if let gs = gameState {
            currentDate = gs.season.currentDate
            gs.currentScreen = .dashboard
        }
    }

    private func collectDayResults(_ gs: GameState) -> DayResults {
        DayResults(
            date: gs.season.currentDate,
            matchResults: gs.season.fixtures
                .filter { $0.isPlayed && $0.date == gs.season.currentDate }
                .compactMap { $0.result },
            transfers: [],
            injuries: [],
            news: []
        )
    }

    private func applyDayResults(_ results: DayResults) {
        guard let gs = gameState else { return }
        gs.season.currentDate = results.date
        for result in results.matchResults {
            if let idx = gs.season.fixtures.firstIndex(where: {
                !$0.isPlayed && $0.date <= results.date
                && $0.homeClubId == result.homeClubId
                && $0.awayClubId == result.awayClubId
            }) {
                gs.season.fixtures[idx].result = result
            }
        }
    }

    private func applyDownloadedState(_ downloaded: GameState) {
        guard let gs = gameState else { return }
        gs.clubs = downloaded.clubs
        gs.leagues = downloaded.leagues
        gs.season = downloaded.season
        gs.freeAgents = downloaded.freeAgents
        gs.europeanCompetitions = downloaded.europeanCompetitions
        gs.europeanMatchweek = downloaded.europeanMatchweek
        gs.nationalTeams = downloaded.nationalTeams
        gs.internationalTournaments = downloaded.internationalTournaments
    }
}
