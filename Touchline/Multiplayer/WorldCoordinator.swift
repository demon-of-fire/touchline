import Foundation
import Observation

/// Runs a shared world. Both players manage their clubs at the same time and
/// every change reaches the other within a second or two. When both are
/// ready the calendar moves on for both: the host's device plays the days,
/// and the guest's device reads the results from it. `turn` counts those
/// moves, so after a dropped connection the newer copy is known.
@Observable
@MainActor
public final class WorldCoordinator {

    public enum Phase {
        case lobby
        case pickingClubs
        case syncing
        case playing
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
    private var playing: Bool { phase == .playing }
    /// Ready for the calendar to move on.
    private(set) var iAmReady = false
    private(set) var friendReady = false
    /// Seconds until the calendar moves on because the friend is ready.
    private(set) var movingOnIn: Int?
    private(set) var simulating: Simulation?
    private(set) var friendStatus: FriendStatus?
    private(set) var messages: [FriendMessage] = []
    private(set) var unreadMessages = 0
    var isReadingMessages = false { didSet { if isReadingMessages { unreadMessages = 0 } } }
    @ObservationIgnored private var sentStatus: FriendStatus?
    /// The calendar is moving, so nothing else may change the world.
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var wantsMoreTime = false
    @ObservationIgnored private var deadline: Date?
    @ObservationIgnored private var pulse: Task<Void, Never>?
    /// The world as both devices know it: changes are measured from here.
    @ObservationIgnored private var agreed: GameState?
    /// Changes the friend may not have seen yet. Numbers start from the
    /// clock, so they keep rising after the app is restarted.
    @ObservationIgnored private var sent: [WorldPatch] = []
    @ObservationIgnored private var lastSeq = Int(Date().timeIntervalSince1970 * 1000)
    @ObservationIgnored private var lastSeen = 0
    @ObservationIgnored private var friendSaw = 0
    /// Whole worlds on their way out. Changes wait, so they never arrive first.
    @ObservationIgnored private var outgoing = 0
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

    /// Simulating from the Calendar: this player's matches get an instant
    /// result and they are always ready to move on.
    struct Simulation {
        var target: GameState.SimTarget
        var stopsForMail: Bool
        var played = 0
        var seen: Set<UUID>
    }

    private static let secondsToMoveOn = 45.0

    /// Both players must be connected for anything to happen.
    public var isConnected: Bool { playing && room.state == .connected && room.opponentName != nil }
    private var isHost: Bool { room.role == .host }
    var friendName: String { room.opponentName ?? opponentClubName ?? "your friend" }

    /// What the world is waiting for, for Home.
    public var statusMessage: String {
        if phase == .syncing { return progress }
        guard playing else { return "" }
        if !isConnected { return "They need to open this world too." }
        if iAmReady {
            if gameState?.hasMatchDue(opponentClubId) == true { return "\(friendName) still has a match to play. Tap to stay here." }
            return "Waiting for \(friendName) to continue. Tap to stay here."
        }
        if let movingOnIn { return "\(friendName) is ready. Moving on in \(movingOnIn) seconds." }
        return friendReady ? "\(friendName) is ready." : ""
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
        pulse?.cancel()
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
        // The host's copy counts as newer, so both start from the same one.
        gs.sharedWorldTurn = room.role == .host ? 2 : 0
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
                gs.sharedWorldTurn = -1
                gs.takeOverExistingClub(clubId: info.myClubId)
            }
            opponentClubName = info.opponentClubName
            open(info.id, club: info.myClubId, friend: info.opponentClubId)
        } catch {
            errorMessage = "Could not open the world: \(error.localizedDescription)"
            phase = .lobby
        }
    }

    /// Carries on in the world now in memory.
    func open(_ id: String, club: UUID, friend: UUID) {
        guard let gs = gameState else { return }
        worldId = id
        myClubId = club
        opponentClubId = friend
        gs.sharedWorldOpponentClubId = friend
        enterGame(gs)
        start()
    }

    private func enterGame(_ gs: GameState) {
        phase = .playing
        gs.sharedWorldHoldsTurn = isConnected
        gs.isMatchInProgress = false
        gs.currentScreen = .dashboard
        agreed = gs.makeSnapshot()
        let room = room
        gs.linkedMatch = LinkedMatch(gameState: gs, isHost: { room.role == .host }) { message in
            if let data = WorldSync.encode(message) { room.send(.match(data: data)) }
        }
        if room.isLocal { gs.linkedMatch?.shortestMinute = 0.02 }
        try? SaveManager.shared.autoSave(gameState: gs, urgent: true)
        pulse?.cancel()
        pulse = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(room.isLocal ? 50 : 1000))
                guard let self else { return }
                await self.beat()
            }
        }
    }

    // MARK: - Moving the calendar

    /// Continue: moves on once the friend is ready too. A second tap takes it back.
    func pressContinue() {
        guard let gs = gameState, isConnected, !busy, !gs.hasMatchDue(gs.userClubId) else { return }
        if iAmReady {
            iAmReady = false
            simulating = nil
            room.send(.dayReady(turn: gs.sharedWorldTurn, ready: false))
            return
        }
        iAmReady = true
        Task {
            while outgoing > 0 { await pause() }
            guard iAmReady, !busy else { return }
            // Everything done up to now counts before the days are played.
            sendChanges()
            room.send(.dayReady(turn: gs.sharedWorldTurn, ready: true))
            await moveOnIfReady()
        }
    }

    func needMoreTime() {
        wantsMoreTime = true
        deadline = nil
        movingOnIn = nil
    }

    /// Host: plays the days to the next match of either player.
    private func moveOnIfReady() async {
        guard isHost, iAmReady, friendReady, !busy, isConnected, let gs = gameState,
              !gs.hasMatchDue(gs.userClubId), !gs.hasMatchDue(opponentClubId) else { return }
        busy = true
        defer { busy = false }
        await waitForScreen(gs)
        await gs.performInBackground("Moving on…") { $0.advanceSharedWorld() }
        guard gs.sharedWorldId == worldId else { return }
        gs.sharedWorldTurn += 1
        agreed = gs.makeSnapshot()
        sent = []
        dayMoved(gs)
        sendWorld(gs)
        sendAllOffers(gs)
    }

    private func dayMoved(_ gs: GameState) {
        iAmReady = false
        friendReady = false
        needMoreTime()
        wantsMoreTime = false
        errorMessage = nil
        try? SaveManager.shared.autoSave(gameState: gs, urgent: true)
        SharedWorldStore.shared.update(id: worldId, lastDate: gs.season.currentDate)
    }

    private func pause() async { try? await Task.sleep(for: .milliseconds(20)) }

    /// A step on a background copy replaces the whole world when it ends, so
    /// anything arriving meanwhile waits for it.
    private func waitForScreen(_ gs: GameState) async {
        while gs.workingLabel != nil, isOpen { await pause() }
    }

    /// Once a second: sends changes, moves on when the friend has waited
    /// long enough, and plays this side of a simulation.
    private func beat() async {
        guard let gs = gameState, isConnected, !busy, gs.workingLabel == nil, gs.sharedWorldId == worldId else { return }
        sendChanges()
        sendStatus(gs)
        let due = gs.hasMatchDue(gs.userClubId)
        if friendReady, !iAmReady, !due, !wantsMoreTime, simulating == nil {
            let until = deadline ?? Date().addingTimeInterval(Self.secondsToMoveOn)
            deadline = until
            movingOnIn = max(0, Int(until.timeIntervalSinceNow.rounded(.up)))
            // Never while they are in the middle of something else.
            if Date() >= until, gs.currentScreen == .dashboard { pressContinue() }
        } else if movingOnIn != nil {
            deadline = nil
            movingOnIn = nil
        }
        if simulating != nil { await simulateOn(gs, due: due) }
    }

    // MARK: - The friend's side of the screen

    private func sendStatus(_ gs: GameState) {
        let now = gs.friendStatus(isReady: iAmReady, isSimulating: simulating != nil)
        guard now != sentStatus, let data = WorldSync.encode(now) else { return }
        sentStatus = now
        room.send(.friendStatus(data: data))
    }

    private func receiveStatus(_ data: Data) {
        guard playing, let now = WorldSync.decode(FriendStatus.self, from: data) else { return }
        let before = friendStatus?.live
        friendStatus = now
        guard let live = now.live, let gs = gameState else { return }
        let score = "\(gs.clubName(for: live.homeId)) \(live.homeGoals)-\(live.awayGoals) \(gs.clubName(for: live.awayId))"
        if before?.fixtureId != live.fixtureId {
            if !live.isOver { tell("\(friendName) has kicked off: \(score)") }
        } else if let before, !before.isOver, live.isOver {
            tell("Full time for \(friendName): \(score)")
        } else if let before, live.homeGoals + live.awayGoals > before.homeGoals + before.awayGoals {
            tell("GOAL in \(friendName)'s match! \(score), \(live.minute)'")
        }
    }

    /// A line over any screen. Transfer talks waiting for an answer stay.
    private func tell(_ text: String) {
        if notice?.offerId == nil { notice = FriendNotice(offerId: nil, text: text) }
    }

    func sendMessage(_ text: String) {
        let line = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        guard !line.isEmpty, isConnected else { return }
        room.send(.chat(message: line))
        messages.append(FriendMessage(isMine: true, text: line))
    }

    private func receiveMessage(_ text: String) {
        messages.append(FriendMessage(isMine: false, text: String(text.prefix(500))))
        guard !isReadingMessages else { return }
        unreadMessages += 1
        tell("\(friendName): \(text.prefix(120))")
    }

    // MARK: - Simulating

    func simulate(_ target: GameState.SimTarget, stopsForMail: Bool) {
        guard let gs = gameState, isConnected else { return }
        simulating = Simulation(target: target, stopsForMail: stopsForMail, seen: Set(gs.news.map(\.id)))
    }

    func stopSimulating() {
        simulating = nil
        if iAmReady { pressContinue() }
    }

    private func simulateOn(_ gs: GameState, due: Bool) async {
        guard let now = simulating else { return }
        if gs.currentScreen == .postMatch, let match = gs.activeMatchFixture, match.isPlayed {
            // Full time of a match simulated against the friend.
            simulating?.played += 1
            gs.closeFinishedMatch()
            gs.linkedMatch?.close()
            gs.currentScreen = .dashboard
            return
        }
        let fresh = gs.news.filter { !now.seen.contains($0.id) }
        let mail = now.stopsForMail ? fresh.first { gs.isImportantMail($0) } : nil
        simulating?.seen.formUnion(fresh.map(\.id))
        var reached = gs.isEndOfSeason || mail != nil
        switch now.target {
        case .matches(let n): reached = reached || now.played >= n
        case .date(let date): reached = reached || gs.season.currentDate >= date
        case .endOfSeason, .seasons: break
        }
        if reached {
            simulating = nil
            notice = FriendNotice(offerId: nil, text: mail.map { "Stopped for: \($0.headline)." } ?? "Simulation done.")
        } else if due {
            gs.healOverdueUserFixture()
            guard let fixture = gs.todaysUserFixture, gs.selectTodaysUserFixture() else { return }
            if gs.isAgainstFriend(fixture) {
                if gs.linkedMatch?.fixtureId != fixture.id || gs.linkedMatch?.myChoice == nil {
                    gs.linkedMatch?.choose(.simulate, fixtureId: fixture.id)
                }
            } else {
                await gs.performInBackground("Simulating the match…") { game in
                    game.applyTeamTalkIfNeeded()
                    game.simulateFixture(id: fixture.id)
                    game.closeFinishedMatch()
                }
                simulating?.played += 1
            }
        } else if !iAmReady {
            pressContinue()
        }
    }

    // MARK: - Changes

    private func sendChanges(always: Bool = false) {
        guard let gs = gameState, let agreed, isConnected, outgoing == 0,
              var patch = gs.changes(since: agreed, always: always) else { return }
        lastSeq += 1
        patch.seq = lastSeq
        patch.ack = lastSeen
        guard let data = WorldSync.encode(patch) else { return }
        room.send(.worldPatch(data: data))
        sent = (sent.filter { $0.seq > friendSaw } + [patch]).suffix(30)
        self.agreed = gs.makeSnapshot()
    }

    /// Players the friend has just signed whom this device signed too,
    /// before either had heard of the other's deal.
    private func contested(_ patch: WorldPatch, _ gs: GameState) -> Set<UUID> {
        guard let me = gs.userClubId, let squad = gs.userClub.map({ Set($0.players.map(\.id)) }) else { return [] }
        let before = Set(agreed?.club(withId: me)?.players.map(\.id) ?? [])
        let unseen = Set(sent.filter { $0.seq > patch.ack }.flatMap(\.moves).filter { $0.to == me }.map(\.player.id))
        return Set(patch.moves.filter { $0.to == patch.club.id }.map(\.player.id))
            .filter { squad.contains($0) && (!before.contains($0) || unseen.contains($0)) }
    }

    private func receiveChanges(_ data: Data) {
        guard let gs = gameState, playing, let patch = WorldSync.decode(WorldPatch.self, from: data),
              patch.club.id == gs.sharedOpponentId, patch.seq > lastSeen, let agreed else { return }
        lastSeen = patch.seq
        friendSaw = max(friendSaw, patch.ack)
        let knownMoves = Set(gs.transferHistory.map(\.id))
        let knownResults = Set(gs.season.fixtures.lazy.filter(\.isPlayed).map(\.id))
        // Both signed the same man in the same second: the host keeps him.
        let both = contested(patch, gs)
        if !isHost, !both.isEmpty {
            for id in both {
                gs.giveUpSigning(id)
                agreed.giveUpSigning(id)
            }
            for i in sent.indices { sent[i].moves.removeAll { both.contains($0.player.id) } }
        }
        for world in [gs, agreed] {
            world.apply(patch, contested: isHost ? both : [])
            for unseen in sent where unseen.seq > patch.ack { world.reapply(unseen, to: patch.club.id) }
        }
        if let headline = gs.reportFriendNews(knownMoves: knownMoves, knownResults: knownResults) { tell(headline) }
        try? SaveManager.shared.autoSave(gameState: gs)
        if !both.isEmpty { sendChanges(always: true) }
    }

    private func sendWorld(_ gs: GameState) {
        let snapshot = gs.makeSnapshot()
        let id = worldId
        let turn = snapshot.sharedWorldTurn
        outgoing += 1
        let previous = sending
        sending = Task {
            await previous?.value
            var isOut = false
            defer { if !isOut { outgoing -= 1 } }
            do {
                let packed = try await WorldSync.pack(snapshot)
                if packed.count <= Self.socketLimit || room.isLocal {
                    room.send(.worldSnapshot(data: packed, turn: turn, senderHoldsTurn: true))
                    isOut = true
                    outgoing -= 1
                    if !room.isLocal { try? await worldSync.upload(packed, worldId: id) }
                } else {
                    try await worldSync.upload(packed, worldId: id)
                    room.send(.worldSnapshot(data: Data(), turn: turn, senderHoldsTurn: true))
                }
            } catch {
                errorMessage = "Could not send the world: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Transfers between the two players

    /// A signing has just moved a player and money between the two clubs.
    func shareWorld() { sendChanges() }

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

    private func receiveWorld(_ data: Data, turn: Int) async {
        guard let gs = gameState, playing, turn > gs.sharedWorldTurn else { return }
        busy = true
        defer { busy = false }
        do {
            let world = data.isEmpty ? try await worldSync.download(worldId: worldId) : try await WorldSync.unpack(data)
            guard gs.sharedWorldId == worldId else { return }
            await waitForScreen(gs)
            let before = agreed ?? gs.makeSnapshot()
            // The next days are played here too, for this player's club. After
            // missing more than that, the world is simply taken over.
            let follows = turn == gs.sharedWorldTurn + 1
            await gs.performInBackground("Moving on…") { game in
                if follows { game.catchUp(with: world, agreed: before) } else { game.adoptSharedWorld(world, agreed: before) }
            }
            gs.sharedWorldTurn = turn
            let common = gs.makeSnapshot()
            common.clubs = world.clubs
            common.season = world.season
            common.freeAgents = world.freeAgents
            common.transferHistory = world.transferHistory
            common.transferInstallments = world.transferInstallments
            agreed = common
            sent = []
            dayMoved(gs)
            sendChanges(always: true)
            sendAllOffers(gs)
        } catch {
            errorMessage = "Could not read the world: \(error.localizedDescription)"
            await pause()
            // Asks for it again: the sender sees our older turn number.
            room.send(.worldStatus(turn: gs.sharedWorldTurn, holdsTurn: false))
        }
    }

    /// The newer copy wins. With equal copies each repeats what the other
    /// may have missed; changes already seen are ignored by their number.
    private func compare(turn: Int) {
        guard let gs = gameState, playing else { return }
        if gs.sharedWorldTurn > turn {
            sendWorld(gs)
        } else if gs.sharedWorldTurn == turn {
            for patch in sent where patch.seq > friendSaw {
                if let data = WorldSync.encode(patch) { room.send(.worldPatch(data: data)) }
            }
            sendChanges(always: true)
            if iAmReady { room.send(.dayReady(turn: turn, ready: true)) }
        }
    }

    // MARK: - Messages

    private func handle(_ message: MultiplayerMessage) async {
        while busy, isOpen { await pause() }
        if playing, let gs = gameState { await waitForScreen(gs) }
        switch message {
        case .worldReady(let id):
            if !playing { await fetchNewWorld(id: id) }
        case .worldClubSelected(let clubId):
            guard !playing else { return }
            opponentClubId = clubId
            beginIfBothPicked()
        case .opponentJoined:
            if playing, let gs = gameState {
                gs.sharedWorldHoldsTurn = true
                friendReady = false
                sentStatus = nil
                room.send(.worldStatus(turn: gs.sharedWorldTurn, holdsTurn: true))
                sendAllOffers(gs)
                gs.linkedMatch?.friend(isHere: true)
            }
        case .opponentLeft:
            gameState?.sharedWorldHoldsTurn = false
            friendReady = false
            friendStatus = nil
            gameState?.linkedMatch?.friend(isHere: false)
        case .worldStatus(let turn, _):
            compare(turn: turn)
        case .friendStatus(let data):
            receiveStatus(data)
        case .chat(let text):
            receiveMessage(text)
        case .worldPatch(let data):
            receiveChanges(data)
        case .dayReady(let turn, let ready):
            guard turn == gameState?.sharedWorldTurn else { return }
            friendReady = ready
            await moveOnIfReady()
        case .match(let data):
            if let message = WorldSync.decode(MatchMessage.self, from: data) { gameState?.linkedMatch?.receive(message) }
        case .transferOffer(let data):
            receiveOffer(data)
        case .worldSnapshot(let data, let turn, _):
            await receiveWorld(data, turn: turn)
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
