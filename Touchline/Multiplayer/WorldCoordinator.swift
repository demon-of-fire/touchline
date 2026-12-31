import Foundation
import Observation

/// Runs a shared world. One player at a time holds the turn and may move the
/// calendar; passing it sends the whole world to the other player. `turn`
/// counts the handovers, so after a dropped connection both devices agree on
/// which copy is newer.
@Observable
@MainActor
public final class WorldCoordinator {

    public enum Phase {
        case lobby
        case pickingClubs
        case syncing
        case myTurn
        case waitingForOpponent
    }

    public private(set) var phase: Phase = .lobby
    public private(set) var opponentClubId: UUID?
    public private(set) var opponentClubName: String?
    public var errorMessage: String?
    /// The friend's latest move in transfer talks, shown over any screen.
    var notice: FriendNotice?

    public let room: RoomManager
    private let worldSync: WorldSync
    @ObservationIgnored private weak var gameState: GameState?
    private var worldId = ""
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    private var myClubId: UUID?
    private var playing = false
    private var progress = ""
    /// Worlds go out one after another, so an older copy never lands last.
    @ObservationIgnored private var sending: Task<Void, Never>?

    /// Larger worlds go through the server instead of the socket.
    private static let socketLimit = 2 * 1024 * 1024

    public init(room: RoomManager, gameState: GameState) {
        self.room = room
        self.worldSync = WorldSync(room: room)
        self.gameState = gameState
    }

    /// Both players must be connected for the world to move.
    public var canAdvance: Bool {
        phase == .myTurn && room.opponentName != nil
    }

    public var statusMessage: String {
        if phase == .syncing { return progress }
        guard playing else { return "" }
        if room.opponentName == nil { return "They need to open this world too." }
        return phase == .waitingForOpponent ? "It is their turn." : ""
    }

    /// False once the player has backed out while something was loading.
    private var isOpen: Bool { gameState?.worldCoordinator === self }

    // MARK: - Lifecycle

    public func start() {
        guard listenTask == nil, let stream = room.messages else { return }
        listenTask = Task { [weak self] in
            for await message in stream {
                guard let self else { return }
                await self.handle(message)
            }
        }
    }

    public func stop() {
        listenTask?.cancel()
        room.disconnect()
    }

    // MARK: - Setup

    /// Host: builds a brand-new world, never the career in memory.
    public func startNewWorld(datapack: String?) async {
        guard phase == .lobby, let gs = gameState else { return }
        phase = .syncing
        progress = "Creating the world..."
        let world = await Task.detached(priority: .userInitiated) {
            // The pack chosen for single-player careers is put back afterwards.
            let store = DatapackStore.shared
            let previous = store.activeName
            store.activeName = datapack
            defer { store.activeName = previous }
            return GameState.makeFreshWorld()
        }.value
        world.gameMode = .manageClub
        do {
            let id = UUID().uuidString
            progress = "Sending the world..."
            try await worldSync.upload(try await WorldSync.pack(world.makeSnapshot()), worldId: id)
            guard isOpen else { return }
            worldId = id
            gs.openSharedWorld(id: id, world: world)
            worldSync.sendWorldReady(worldId: id)
            phase = .pickingClubs
        } catch {
            errorMessage = "Could not create the world: \(error.localizedDescription)"
            phase = .lobby
        }
    }

    /// Guest: fetches the world the host just made.
    private func fetchNewWorld(id: String) async {
        guard let gs = gameState else { return }
        phase = .syncing
        progress = "Downloading the world..."
        do {
            let world = try await worldSync.download(worldId: id)
            guard isOpen else { return }
            worldId = id
            gs.openSharedWorld(id: id, world: world)
            phase = .pickingClubs
        } catch {
            errorMessage = "Could not download the world: \(error.localizedDescription)"
            phase = .lobby
        }
    }

    public func selectClub(_ clubId: UUID) {
        guard phase == .pickingClubs, myClubId == nil, clubId != opponentClubId else { return }
        myClubId = clubId
        gameState?.userClubId = clubId
        worldSync.sendClubSelected(clubId: clubId)
        beginIfBothPicked()
    }

    private func beginIfBothPicked() {
        guard let gs = gameState, let mine = myClubId, let theirs = opponentClubId else { return }
        if mine == theirs {
            // Both tapped the same club at once: the host keeps it.
            if room.role == .host {
                opponentClubId = nil
            } else {
                myClubId = nil
                gs.userClubId = nil
                errorMessage = "Your friend picked that club first. Choose another."
            }
            return
        }
        errorMessage = nil
        gs.sharedWorldOpponentClubId = theirs
        gs.sharedWorldTurn = 1
        gs.sharedWorldHoldsTurn = room.role == .host
        gs.takeOverExistingClub(clubId: mine)
        gs.beginCareer(challenge: nil, ironman: false)
        opponentClubName = gs.club(withId: theirs)?.name
        enterGame(gs)
        saveWorldInfo(gs)
        // From here on both meet in the world's own room, which is also where
        // a resumed game connects.
        let id = worldId
        Task {
            do { try await room.connectToWorld(id: id) } catch { errorMessage = "Could not connect." }
        }
    }

    /// Opens a world from the list. Play starts once the friend is there too.
    public func resume(_ info: SharedWorldInfo) async {
        guard let gs = gameState else { return }
        phase = .syncing
        progress = "Opening the world..."
        worldId = info.id
        do {
            let local = await Task.detached(priority: .userInitiated) {
                try? SaveManager.shared.loadSharedWorld(id: info.id)
            }.value
            let world: GameState
            if let local { world = local } else { world = try await worldSync.download(worldId: info.id) }
            guard isOpen else { return }
            gs.openSharedWorld(id: info.id, world: world)
            if local == nil {
                gs.sharedWorldTurn = 0
                gs.sharedWorldHoldsTurn = false
                gs.takeOverExistingClub(clubId: info.myClubId)
            }
            myClubId = info.myClubId
            opponentClubId = info.opponentClubId
            opponentClubName = info.opponentClubName
            gs.sharedWorldOpponentClubId = info.opponentClubId
            enterGame(gs)
            start()
        } catch {
            errorMessage = "Could not open the world: \(error.localizedDescription)"
            phase = .lobby
        }
    }

    private func enterGame(_ gs: GameState) {
        playing = true
        phase = gs.sharedWorldHoldsTurn ? .myTurn : .waitingForOpponent
        gs.isMatchInProgress = false
        gs.currentScreen = .dashboard
        try? SaveManager.shared.autoSave(gameState: gs, urgent: true)
    }

    // MARK: - Turns

    /// Hands over only when the other player has a match to play first.
    public func passTurnIfOpponentIsDue() {
        if gameState?.sharedOpponentIsDue == true { passTurn() }
    }

    /// After the full-time report of the player's own match.
    public func finishedMatch() {
        passTurn()
    }

    private func passTurn() {
        guard let gs = gameState, phase == .myTurn else { return }
        gs.sharedWorldTurn += 1
        gs.sharedWorldHoldsTurn = false
        phase = .waitingForOpponent
        try? SaveManager.shared.autoSave(gameState: gs, urgent: true)
        SharedWorldStore.shared.update(id: worldId, lastDate: gs.season.currentDate)
        sendWorld(gs)
        // Talks closed by the calendar were settled on a background copy.
        sendAllOffers(gs)
    }

    private func sendWorld(_ gs: GameState) {
        let snapshot = gs.makeSnapshot()
        let id = worldId
        let turn = snapshot.sharedWorldTurn
        let holds = snapshot.sharedWorldHoldsTurn
        let previous = sending
        sending = Task {
            await previous?.value
            do {
                let packed = try await WorldSync.pack(snapshot)
                if packed.count <= Self.socketLimit {
                    room.send(.worldSnapshot(data: packed, turn: turn, senderHoldsTurn: holds))
                    try? await worldSync.upload(packed, worldId: id)
                } else {
                    try await worldSync.upload(packed, worldId: id)
                    room.send(.worldSnapshot(data: Data(), turn: turn, senderHoldsTurn: holds))
                }
            } catch {
                errorMessage = "Could not send the world: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Transfers between the two players

    /// Sends the world at once, keeping the turn: a signing has just moved a
    /// player and money between the two clubs.
    func shareWorld() {
        guard let gs = gameState, phase == .myTurn else { return }
        gs.sharedWorldTurn += 1
        try? SaveManager.shared.autoSave(gameState: gs, urgent: true)
        sendWorld(gs)
    }

    func sendOffer(_ offer: TransferOffer) {
        var copy = offer
        // What the player asks for in private stays private.
        copy.demandedWage = nil
        copy.baseWageDemand = nil
        copy.askPackage = nil
        if !copy.isLoan { copy.offeredWage = nil }
        guard let data = try? JSONEncoder().encode(copy) else { return }
        room.send(.transferOffer(offerJSON: data))
    }

    /// Repeats every offer after a reconnect; known ones are ignored.
    private func sendAllOffers(_ gs: GameState) {
        for offer in gs.pendingTransferOffers where gs.isFriendOffer(offer) { sendOffer(offer) }
    }

    private func receiveOffer(_ data: Data) {
        guard let gs = gameState, playing, gs.sharedWorldId == worldId,
              let offer = try? JSONDecoder().decode(TransferOffer.self, from: data),
              let text = gs.receiveFriendOffer(offer) else { return }
        notice = FriendNotice(offerId: offer.id, text: text)
        try? SaveManager.shared.autoSave(gameState: gs)
    }

    private func receiveWorld(_ data: Data, turn: Int, senderHoldsTurn: Bool) async {
        guard let gs = gameState, playing, turn > gs.sharedWorldTurn else { return }
        do {
            let world = data.isEmpty ? try await worldSync.download(worldId: worldId) : try await WorldSync.unpack(data)
            guard gs.sharedWorldId == worldId else { return }
            gs.adoptSharedWorld(world)
            gs.sharedWorldTurn = turn
            gs.sharedWorldHoldsTurn = !senderHoldsTurn
            phase = senderHoldsTurn ? .waitingForOpponent : .myTurn
            errorMessage = nil
            try? SaveManager.shared.autoSave(gameState: gs, urgent: true)
            SharedWorldStore.shared.update(id: worldId, lastDate: gs.season.currentDate)
        } catch {
            // Asks for it again: the sender sees our older turn number.
            room.send(.worldStatus(turn: gs.sharedWorldTurn, holdsTurn: gs.sharedWorldHoldsTurn))
        }
    }

    /// The newer copy wins. With equal copies exactly one player holds the
    /// turn; if that ever breaks, the host takes it.
    private func compare(turn: Int, holdsTurn: Bool) {
        guard let gs = gameState, playing else { return }
        if gs.sharedWorldTurn > turn {
            sendWorld(gs)
        } else if gs.sharedWorldTurn == turn, gs.sharedWorldHoldsTurn == holdsTurn {
            gs.sharedWorldHoldsTurn = room.role == .host
            phase = gs.sharedWorldHoldsTurn ? .myTurn : .waitingForOpponent
        }
    }

    // MARK: - Messages

    private func handle(_ message: MultiplayerMessage) async {
        switch message {
        case .worldReady(let id):
            if !playing { await fetchNewWorld(id: id) }
        case .worldClubSelected(let clubId):
            guard !playing else { return }
            opponentClubId = clubId
            beginIfBothPicked()
        case .opponentJoined:
            if playing, let gs = gameState {
                room.send(.worldStatus(turn: gs.sharedWorldTurn, holdsTurn: gs.sharedWorldHoldsTurn))
                sendAllOffers(gs)
            }
        case .worldStatus(let turn, let holds):
            compare(turn: turn, holdsTurn: holds)
        case .transferOffer(let data):
            receiveOffer(data)
        case .worldSnapshot(let data, let turn, let holds):
            await receiveWorld(data, turn: turn, senderHoldsTurn: holds)
        default:
            break
        }
    }

    private func saveWorldInfo(_ gs: GameState) {
        guard let mine = myClubId, let theirs = opponentClubId else { return }
        SharedWorldStore.shared.save(SharedWorldInfo(
            id: worldId,
            myClubId: mine, myClubName: gs.club(withId: mine)?.name ?? "My Club",
            opponentClubId: theirs, opponentClubName: opponentClubName ?? "Opponent",
            opponentPlayerName: room.opponentName ?? "Friend",
            lastDate: gs.season.currentDate
        ))
    }
}
