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

    /// Pass the turn after advancing the calendar. Sends a compressed
    /// snapshot over the WebSocket so the opponent gets it instantly,
    /// then uploads to the server in the background for persistence.
    public func passTurn() {
        guard let gs = gameState else { return }
        sendSnapshot(gs)
        phase = .waitingForOpponent
        statusMessage = "Waiting for \(opponentClubName ?? "opponent")..."
        backgroundUpload(gs)
    }

    /// Pass the turn after a match (played or simulated).
    public func finishedMatch() {
        guard let gs = gameState else { return }
        gs.finishMatchweekAfterUserMatch()
        currentDate = gs.season.currentDate
        sendSnapshot(gs)
        phase = .waitingForOpponent
        statusMessage = "Waiting for \(opponentClubName ?? "opponent")..."
        backgroundUpload(gs)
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
            // Unused now. Snapshots arrive via .worldSnapshot.
            break

        case .worldSnapshot(let compressed):
            receiveSnapshot(compressed)

        case .opponentLeft:
            statusMessage = "Opponent disconnected."

        default:
            break
        }
    }

    // MARK: - Snapshot Sync

    /// Encode and send the game state as a compressed snapshot over WebSocket.
    private func sendSnapshot(_ gs: GameState) {
        let snapshot = gs.makeSnapshot()
        guard let data = try? JSONEncoder.iso8601.encode(snapshot) else { return }
        let compressed = SaveManager.pack(data)
        room.send(.worldSnapshot(data: compressed))
    }

    /// Receive a compressed snapshot and apply it.
    private func receiveSnapshot(_ compressed: Data) {
        guard let gs = gameState else { return }
        do {
            let unpacked = try SaveManager.unpack(compressed)
            let downloaded = try JSONDecoder.iso8601.decode(GameState.self, from: unpacked)
            applyDownloadedState(downloaded)
            phase = .myTurn
            currentDate = gs.season.currentDate
            statusMessage = ""
        } catch {
            // Fallback: download from server
            Task { await downloadFullStateFromServer() }
        }
    }

    /// Fallback if the WebSocket snapshot failed.
    private func downloadFullStateFromServer() async {
        guard !worldId.isEmpty else { return }
        do {
            let downloaded = try await worldSync.download(worldId: worldId)
            await MainActor.run {
                applyDownloadedState(downloaded)
                phase = .myTurn
                if let gs = gameState { currentDate = gs.season.currentDate }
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

    private func handleOpponentReconnected() {
        if iAmHost {
            guard let gs = gameState else { return }
            sendSnapshot(gs)
            phase = .myTurn
            currentDate = gs.season.currentDate
            statusMessage = ""
            gs.currentScreen = .dashboard
            backgroundUpload(gs)
        } else {
            phase = .syncing
            statusMessage = "Syncing..."
            // The host will send a snapshot; we wait for .worldSnapshot.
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

    private func backgroundUpload(_ gs: GameState) {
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

private extension JSONEncoder {
    static let iso8601: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
}

private extension JSONDecoder {
    static let iso8601: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
