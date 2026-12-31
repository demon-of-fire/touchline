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
            gs.sharedWorldId = worldId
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
                gameState?.sharedWorldId = worldId
                phase = .pickingClubs
                statusMessage = "Pick your club."
            }
        } catch {
            errorMessage = "Download failed: \(error.localizedDescription)"
            phase = .lobby
        }
    }

    /// Resume from a previously saved shared world. Connect via world ID,
    /// wait for opponent to also connect.
    public func resumeFromSave() async {
        guard let gs = gameState, let savedId = gs.sharedWorldId else { return }
        worldId = savedId
        opponentClubId = gs.sharedWorldOpponentClubId
        if let oid = opponentClubId, let club = gs.clubs.first(where: { $0.id == oid }) {
            opponentClubName = club.name
        }
        myClubChosen = true
        opponentClubChosen = true
        phase = .waitingForOpponent
        statusMessage = "Waiting for opponent to join..."
    }

    // MARK: - Game Flow

    public var canAdvance: Bool {
        phase == .myTurn
    }

    public func passTurn() {
        guard let gs = gameState else { return }
        worldSync.sendTurnPassed()
        phase = .waitingForOpponent
        statusMessage = "Waiting for \(opponentClubName ?? "opponent")..."
        uploadAndSave(gs)
    }

    public func finishedMatch() {
        guard let gs = gameState else { return }
        gs.finishMatchweekAfterUserMatch()
        worldSync.sendTurnPassed()
        phase = .waitingForOpponent
        currentDate = gs.season.currentDate
        statusMessage = "Waiting for \(opponentClubName ?? "opponent")..."
        uploadAndSave(gs)
    }

    // MARK: - Message Handling

    private func handle(_ message: MultiplayerMessage) {
        switch message {
        case .worldReady(let id):
            worldId = id
            gameState?.sharedWorldId = id
            if !iAmHost {
                Task { await downloadWorld() }
            }

        case .worldClubSelected(let clubId):
            opponentClubId = clubId
            gameState?.sharedWorldOpponentClubId = clubId
            if let gs = gameState, let club = gs.clubs.first(where: { $0.id == clubId }) {
                opponentClubName = club.name
            }
            opponentClubChosen = true
            checkBothReady()

        case .opponentJoined:
            if myClubChosen && opponentClubChosen {
                handleOpponentReconnected()
            }

        case .turnPassed:
            Task { await downloadFullState() }

        case .opponentLeft:
            statusMessage = "Opponent disconnected."

        default:
            break
        }
    }

    // MARK: - Full State Sync

    /// After opponent passes their turn, download the full save from server.
    private func downloadFullState() async {
        guard !worldId.isEmpty else { return }
        do {
            let downloaded = try await worldSync.download(worldId: worldId)
            await MainActor.run {
                applyDownloadedState(downloaded)
                phase = .myTurn
                if let gs = gameState {
                    currentDate = gs.season.currentDate
                }
                statusMessage = ""
            }
        } catch {
            await MainActor.run {
                phase = .myTurn
                if let gs = gameState { currentDate = gs.season.currentDate }
                statusMessage = ""
            }
        }
    }

    /// When opponent reconnects to a resumed world, both sides are ready.
    private func handleOpponentReconnected() {
        if iAmHost {
            Task {
                guard let gs = gameState else { return }
                try? await worldSync.upload(gameState: gs, worldId: worldId)
                await MainActor.run {
                    phase = .myTurn
                    currentDate = gs.season.currentDate
                    statusMessage = ""
                    gs.currentScreen = .dashboard
                }
            }
        } else {
            Task { await downloadFullState() }
            if let gs = gameState {
                gs.currentScreen = .dashboard
            }
        }
    }

    // MARK: - Helpers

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
            saveWorldInfo(gs)
            try? SaveManager.shared.autoSave(gameState: gs)
        }
    }

    private func uploadAndSave(_ gs: GameState) {
        guard !worldId.isEmpty else { return }
        Task {
            try? await worldSync.upload(gameState: gs, worldId: worldId)
            await MainActor.run {
                SharedWorldStore.shared.update(id: worldId, lastDate: gs.season.currentDate)
                try? SaveManager.shared.autoSave(gameState: gs)
            }
        }
    }

    private func saveWorldInfo(_ gs: GameState) {
        guard !worldId.isEmpty,
              let myId = gs.userClubId,
              let opId = opponentClubId else { return }
        let myName = gs.clubs.first(where: { $0.id == myId })?.name ?? "My Club"
        let opName = opponentClubName ?? "Opponent"
        let playerName = room.opponentName ?? "Friend"
        let info = SharedWorldInfo(
            id: worldId,
            myClubId: myId, myClubName: myName,
            opponentClubId: opId, opponentClubName: opName,
            opponentPlayerName: playerName,
            lastDate: gs.season.currentDate
        )
        SharedWorldStore.shared.save(info)
    }

    private func applyDownloadedState(_ downloaded: GameState) {
        guard let gs = gameState else { return }
        gs.clubs = downloaded.clubs
        gs.leagues = downloaded.leagues
        gs.season = downloaded.season
        gs.freeAgents = downloaded.freeAgents
        gs.transferHistory = downloaded.transferHistory
        gs.pendingTransferOffers = downloaded.pendingTransferOffers
        gs.news = downloaded.news
        gs.europeanCompetitions = downloaded.europeanCompetitions
        gs.europeanMatchweek = downloaded.europeanMatchweek
        gs.nationalTeams = downloaded.nationalTeams
        gs.internationalTournaments = downloaded.internationalTournaments
        gs.domesticCups = downloaded.domesticCups
        gs.rivalries = downloaded.rivalries
        gs.europeanQualifiers = downloaded.europeanQualifiers
    }
}
