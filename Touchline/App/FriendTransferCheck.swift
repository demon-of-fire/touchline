import Foundation

/// Plays both sides of a shared world's transfer talks on one device, passing
/// each move across the way the server does. Runs only with -uitest-friend.
extension UITestHarness {

    /// One part per launch, so the parts can run side by side.
    private static let parts = ["-uitest-friend", "-uitest-together", "-uitest-duel", "-uitest-shape-career", "-uitest-shape-damaged", "-uitest-shape-world", "-uitest-shape-duel"]
    private static var part: String? { ProcessInfo.processInfo.arguments.first(where: parts.contains) }
    static var checksFriends: Bool { part != nil }

    private static func step(_ name: String) { NSLog("FRIEND CHECK: %@", name) }

    /// The seller's side with a fresh bid waiting, once every check passed.
    /// Runs behind the splash: done before the first frame, it takes long
    /// enough for iOS to end the launch.
    @MainActor
    static func makeFriendState() async -> GameState {
        // Lets the splash draw first.
        try? await Task.sleep(for: .milliseconds(500))
        if part == "-uitest-together" { await checkTogether(); return passed() }
        if part == "-uitest-duel" { await checkDuel(); return passed() }
        if let part, part.hasPrefix("-uitest-shape") { return await shapeState(part) }
        step("building the world")
        let buyer = await Task.detached(priority: .userInitiated) { GameState.makeFreshWorld() }.value
        let sides = buyer.clubs.filter { $0.leagueTier == .eng1 }.sorted { $0.reputation > $1.reputation }
        guard sides.count > 3 else { fail("no clubs") }
        // Clubs of the same standing, so no player refuses the move.
        let mine = sides[0].id, theirs = sides[1].id
        let seller = clone(buyer)
        enter(buyer, club: mine, friend: theirs)
        enter(seller, club: theirs, friend: mine)
        guard buyer.isTransferWindowOpen else { fail("window closed on \(buyer.season.currentDate)") }
        if let i = buyer.clubs.firstIndex(where: { $0.id == mine }) {
            buyer.clubs[i].finances.transferBudget = 900_000_000
            buyer.clubs[i].finances.balance = 900_000_000
            buyer.clubs[i].finances.wageBudget = 50_000_000
        }
        seller.adoptSharedWorld(clone(buyer))
        var agreed = buyer.makeSnapshot()

        guard let squad = seller.userClub?.players.filter({ !$0.isOnLoan }).sorted(by: { $0.overall < $1.overall }), squad.count > 20 else { fail("squad") }

        step("a sale")
        await Task.yield()
        // A sale: a bid, a higher price, the price met, a contract, and the player moves.
        let star = squad[0]
        let money = seller.userClub?.finances.balance ?? 0
        expect(buyer.negotiateTransferFee(playerId: star.id, fee: star.value / 2).kind == .sent, "the bid was answered by the computer")
        expect(owner(of: star, in: buyer) == theirs, "the player moved before anyone agreed")
        expect(pass(buyer, to: seller, star) != nil, "the seller heard nothing")
        expect(pass(buyer, to: seller, star) == nil, "a repeat was reported twice")
        let bid = offer(star, in: seller)
        expect(bid.isIncoming && bid.status == .pending && seller.isMyMove(bid), "the seller cannot answer")
        seller.counterFriendBid(offerId: bid.id, askingFee: star.value * 2)
        expect(pass(seller, to: buyer, star) != nil && offer(star, in: buyer).counterFee == star.value * 2, "the price did not arrive")
        expect(buyer.negotiateTransferFee(playerId: star.id, fee: star.value * 2).kind == .feeAgreed, "the price was not honoured")
        expect(pass(buyer, to: seller, star) != nil, "the seller did not hear it was accepted")
        let contract = buyer.negotiatePersonalTerms(playerId: star.id, wage: max(20_000, star.wage * 4), years: 4)
        expect(contract.kind == .completed, "no contract: \(contract.message)")
        expect(pass(buyer, to: seller, star) != nil && offer(star, in: seller).status == .completed, "the seller did not hear it is done")
        send(buyer, to: seller, since: &agreed)
        expect(owner(of: star, in: seller) == mine && owner(of: star, in: buyer) == mine, "the clubs disagree on who has him")
        expect((seller.userClub?.finances.balance ?? 0) == money + star.value * 2, "the seller was not paid")

        step("a loan")
        await Task.yield()
        // A loan goes through as soon as the friend agrees.
        let youngster = squad[1]
        let terms = LoanProposal(wageShare: 50, fee: 10_000, role: .regular, recallClause: true, terms: .plain, purchaseFee: 0)
        guard case .sent = buyer.proposeLoan(playerId: youngster.id, terms) else { fail("the loan was answered by the computer") }
        _ = pass(buyer, to: seller, youngster)
        seller.acceptIncomingOffer(offerId: offer(youngster, in: seller).id)
        _ = pass(seller, to: buyer, youngster)
        expect(owner(of: youngster, in: buyer) == mine, "the loan did not go through")
        _ = pass(buyer, to: seller, youngster)
        send(buyer, to: seller, since: &agreed)
        expect(owner(of: youngster, in: seller) == mine, "the lender still has him")

        step("a refusal")
        await Task.yield()
        // A refusal keeps him where he is.
        let keeper = squad[2]
        _ = buyer.negotiateTransferFee(playerId: keeper.id, fee: keeper.value)
        _ = pass(buyer, to: seller, keeper)
        seller.rejectIncomingOffer(offerId: offer(keeper, in: seller).id)
        _ = pass(seller, to: buyer, keeper)
        expect(offer(keeper, in: buyer).status == .rejected && owner(of: keeper, in: buyer) == theirs, "a refusal did not hold")

        step("both at once")
        await Task.yield()
        // Both move at once: one pulls out as the other accepts.
        let crossed = squad[3]
        _ = buyer.negotiateTransferFee(playerId: crossed.id, fee: crossed.value)
        _ = pass(buyer, to: seller, crossed)
        buyer.withdrawOffer(offerId: offer(crossed, in: buyer).id)
        seller.acceptIncomingOffer(offerId: offer(crossed, in: seller).id)
        let fromBuyer = offer(crossed, in: buyer), fromSeller = offer(crossed, in: seller)
        _ = seller.receiveFriendOffer(fromBuyer)
        _ = buyer.receiveFriendOffer(fromSeller)
        expect(offer(crossed, in: buyer).status == .withdrawn && offer(crossed, in: seller).status == .withdrawn, "the two sides ended up apart")

        // Alone in the world, nothing that changes both clubs goes through.
        seller.sharedWorldHoldsTurn = false
        expect(seller.negotiateTransferFee(playerId: star.id, fee: 1).kind == .rejected, "a bid went in while the friend was away")
        seller.sharedWorldHoldsTurn = true

        NSLog("FRIEND CHECK PASSED")

        // Left on screen: a live bid, as the seller sees it.
        let wanted = squad[squad.count - 1]
        buyer.pendingTransferOffers.append(TransferOffer(playerId: wanted.id, fromClubId: theirs, toClubId: mine, fee: wanted.value))
        let live = offer(wanted, in: buyer)
        let text = seller.receiveFriendOffer(live)
        let world = WorldCoordinator(room: RoomManager(), gameState: seller)
        seller.worldCoordinator = world
        world.notice = text.map { FriendNotice(offerId: live.id, text: $0) }
        seller.currentScreen = .dashboard
        return seller
    }

    private static func enter(_ state: GameState, club: UUID, friend: UUID) {
        state.gameMode = .manageClub
        state.sharedWorldId = "friend-check"
        state.sharedWorldOpponentClubId = friend
        state.sharedWorldHoldsTurn = true
        state.takeOverExistingClub(clubId: club)
        state.beginCareer(challenge: nil, ironman: false)
    }

    private static func send(_ from: GameState, to: GameState, since agreed: inout GameState) {
        guard let patch = from.changes(since: agreed), let data = WorldSync.encode(patch),
              let received = WorldSync.decode(WorldPatch.self, from: data) else { fail("no changes to send") }
        to.apply(received)
        agreed = from.makeSnapshot()
    }

    private static func clone(_ state: GameState) -> GameState {
        do { return try JSONDecoder().decode(GameState.self, from: JSONEncoder().encode(state)) } catch { fail("copy: \(error)") }
    }

    @MainActor
    private static func pass(_ from: GameState, to: GameState, _ player: Player) -> String? {
        guard let data = try? JSONEncoder().encode(offer(player, in: from)),
              let sent = try? JSONDecoder().decode(TransferOffer.self, from: data) else { fail("offer encoding") }
        return to.receiveFriendOffer(sent)
    }

    private static func offer(_ player: Player, in state: GameState) -> TransferOffer {
        guard let found = state.pendingTransferOffers.last(where: { $0.playerId == player.id && state.isFriendOffer($0) }) else {
            fail("no talks for \(player.fullName)")
        }
        return found
    }

    private static func owner(of player: Player, in state: GameState) -> UUID? {
        state.player(withId: player.id)?.club?.id
    }

    private static func expect(_ condition: Bool, _ problem: String) { if !condition { fail(problem) } }

    private static func fail(_ problem: String) -> Never {
        NSLog("FRIEND CHECK FAILED: %@", problem)
        fatalError(problem)
    }
}

// MARK: - Both players at the same time

/// Two devices in one app: each side has its own game and coordinator, and
/// every message goes through the real encoding.
extension UITestHarness {

    /// The friend's side, kept alive while the screens are tapped.
    @MainActor private static var friendSide: [AnyObject] = []

    /// A shape picked on the Club screen lasts: the next day, and after a match
    /// that had its own lineup.
    @MainActor
    private static func checkShapeSticks(_ game: GameState) {
        game.rememberPreferredLineup()
        for shape in [FormationPreset.f352, .f451] {
            game.setFormation(shape)
            let eleven = game.userClub?.tactics.startingXI
            game.restorePreferredLineup()
            expect(game.userClub?.tactics.formation == shape && game.userClub?.tactics.startingXI == eleven, "the eleven went back to its old places")
        }
        game.beginMatchOnlyLineup()
        game.setFormation(.f343)
        game.restoreUsualLineup()
        expect(game.userClub?.tactics.formation == .f343, "the match undid the formation")
        game.setFormation(.f442)
    }

    /// A career, a shared world or a 1v1, ready for the formation to be changed.
    @MainActor
    private static func shapeState(_ part: String) async -> GameState {
        let mine = GameState.makeFreshWorld()
        mine.savesDisabled = true
        let sides = mine.clubs.filter { $0.leagueTier == .eng1 }.sorted { $0.reputation > $1.reputation }
        if part == "-uitest-shape-duel" {
            let friend = mine.makeSnapshot()
            for game in [mine, friend] { game.savesDisabled = true; game.duelFriendId = UUID() }
            let rooms = RoomManager.localPair()
            let a = MatchCoordinator(room: rooms.host, gameState: mine), b = MatchCoordinator(room: rooms.guest, gameState: friend)
            mine.multiplayerCoordinator = a
            await until("the clubs loaded") { !a.clubs.isEmpty && !b.clubs.isEmpty }
            a.selectClub(a.clubs[0])
            b.selectClub(b.clubs[1])
            await until("the picks arrived") { a.opponentClub != nil && b.opponentClub != nil }
            a.setReady()
            b.setReady()
            await until("match day") { mine.currentScreen == .matchDay && friend.currentScreen == .matchDay }
            friendSide = [friend, b, rooms.host, rooms.guest]
            return mine
        }
        if part == "-uitest-shape-world" {
            let friend = clone(mine)
            friend.savesDisabled = true
            enter(mine, club: sides[0].id, friend: sides[1].id)
            enter(friend, club: sides[1].id, friend: sides[0].id)
            mine.sharedWorldTurn = 2
            let rooms = RoomManager.localPair()
            let a = WorldCoordinator(room: rooms.host, gameState: mine), b = WorldCoordinator(room: rooms.guest, gameState: friend)
            mine.worldCoordinator = a
            friend.worldCoordinator = b
            a.open("friend-check", club: sides[0].id, friend: sides[1].id)
            b.open("friend-check", club: sides[1].id, friend: sides[0].id)
            rooms.guest.send(.worldStatus(turn: 0, holdsTurn: true))
            await until("one world") { friend.sharedWorldTurn == 2 }
            // The friend keeps changing things while the menu is open.
            let busy = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    if let i = friend.clubs.firstIndex(where: { $0.isUserClub }) { friend.clubs[i].finances.balance += 1 }
                }
            }
            friendSide = [friend, b, rooms.host, rooms.guest]
            _ = busy
        } else {
            mine.gameMode = .manageClub
            mine.takeOverExistingClub(clubId: sides[0].id)
            mine.beginCareer(challenge: nil, ironman: false)
            if part == "-uitest-shape-damaged" {
                // As an early multiplayer build could leave a save: first the
                // mark on another club, then the same save opened again.
                for i in mine.clubs.indices { mine.clubs[i].isUserClub = mine.clubs[i].id == sides[2].id }
                let reopened = GameState()
                reopened.savesDisabled = true
                reopened.loadCareer(from: clone(mine))
                expect(reopened.clubs.filter(\.isUserClub).map(\.id) == [sides[0].id], "the save was not repaired")
            }
        }
        mine.currentScreen = .squad
        if part == "-uitest-shape-career" { checkShapeSticks(mine) }
        return mine
    }

    @MainActor
    private static func passed() -> GameState {
        NSLog("FRIEND CHECK PASSED")
        let state = GameState.makeFreshWorld()
        state.savesDisabled = true
        state.sharedWorldId = "friend-check"
        let world = WorldCoordinator(room: RoomManager(), gameState: state)
        state.worldCoordinator = world
        // With an offer's id it stays on screen.
        world.notice = FriendNotice(offerId: UUID(), text: "CHECK PASSED")
        state.currentScreen = .settings
        return state
    }

    @MainActor
    private static func checkTogether() async {
        step("two players in one world")
        let start = await Task.detached(priority: .userInitiated) { GameState.makeFreshWorld() }.value
        // Fresh worlds have new ids, so the clubs are found by standing again.
        let sides = start.clubs.filter { $0.leagueTier == .eng1 }.sorted { $0.reputation > $1.reputation }
        let hostClub = sides[0].id, guestClub = sides[1].id
        let host = clone(start), guest = clone(start)
        enter(host, club: hostClub, friend: guestClub)
        enter(guest, club: guestClub, friend: hostClub)
        host.sharedWorldTurn = 2
        for game in [host, guest] { game.savesDisabled = true }
        let rooms = RoomManager.localPair()
        let a = WorldCoordinator(room: rooms.host, gameState: host)
        let b = WorldCoordinator(room: rooms.guest, gameState: guest)
        host.worldCoordinator = a
        guest.worldCoordinator = b
        a.open("friend-check", club: hostClub, friend: guestClub)
        b.open("friend-check", club: guestClub, friend: hostClub)
        rooms.guest.send(.worldStatus(turn: 0, holdsTurn: true))
        await until("the guest took the host's world") { guest.sharedWorldTurn == 2 }
        await settle(host, guest)

        step("signings by both")
        let free = host.freeAgents.sorted { $0.overall > $1.overall }.prefix(3).map(\.id)
        guard free.count == 3 else { fail("no free agents") }
        // One each, and the same man by both in the same moment.
        sign(free[0], for: host)
        sign(free[1], for: guest)
        sign(free[2], for: host)
        sign(free[2], for: guest)
        await until("the signings arrived") {
            [host, guest].allSatisfy {
                $0.player(withId: free[0])?.club?.id == hostClub && $0.player(withId: free[1])?.club?.id == guestClub
                    && $0.player(withId: free[2])?.club?.id == hostClub
            }
        }
        await settle(host, guest)

        step("seeing each other")
        a.sendMessage("good luck")
        guest.currentScreen = .tactics
        await until("the message and the status arrived") {
            b.messages.last?.text == "good luck" && a.friendStatus?.doing == "Working on the team"
        }
        guest.currentScreen = .dashboard

        step("moving on together")
        let day = host.season.currentDate
        a.pressContinue()
        try? await Task.sleep(for: .milliseconds(500))
        expect(host.season.currentDate == day, "the calendar moved with one player ready")
        b.pressContinue()
        await until("the calendar moved for both") { host.sharedWorldTurn == 3 && guest.sharedWorldTurn == 3 }
        expect(host.season.currentDate > day, "the calendar stood still")
        await settle(host, guest)
        step("now \(host.season.currentDate)")

        step("simulating five matches each")
        a.simulate(.matches(5), stopsForMail: false)
        b.simulate(.matches(5), stopsForMail: false)
        await until("both simulations ended", seconds: 400) {
            // The first to finish keeps the other company.
            if a.simulating == nil, b.simulating != nil, !a.iAmReady, host.workingLabel == nil { a.simulate(.matches(1), stopsForMail: false) }
            if b.simulating == nil, a.simulating != nil, !b.iAmReady, guest.workingLabel == nil { b.simulate(.matches(1), stopsForMail: false) }
            return played(host, hostClub) >= 5 && played(guest, guestClub) >= 5
        }
        a.stopSimulating()
        b.stopSimulating()
        await until("the last step ended") { !a.iAmReady && !b.iAmReady && host.sharedWorldTurn == guest.sharedWorldTurn }
        await settle(host, guest)
        step("now \(host.season.currentDate)")

        step("the two meet")
        let derby = Fixture(homeClubId: guestClub, awayClubId: hostClub, matchWeek: host.season.currentWeek,
                            date: host.season.currentDate, competition: GameState.preseasonFriendly)
        for game in [host, guest] { game.season.fixtures.append(derby) }
        await playLinked(host, guest, derby.id)
        await settle(host, guest)

        a.stop()
        b.stop()
    }

    /// Both play it live: a change at half-time by the guest, then full time.
    @MainActor
    private static func playLinked(_ host: GameState, _ guest: GameState, _ id: UUID) async {
        guard let x = host.linkedMatch, let y = guest.linkedMatch else { fail("no linked match") }
        host.matchSettings.speed = .turbo
        x.shortestMinute = 0.02
        x.choose(.play, fixtureId: id)
        y.choose(.simulate, fixtureId: id)
        try? await Task.sleep(for: .milliseconds(200))
        expect(!x.isUnderway, "it started without agreement")
        y.choose(.play, fixtureId: id)
        await until("kick-off on both") { x.isUnderway && y.isUnderway }
        expect(host.currentScreen == .liveMatch && guest.currentScreen == .liveMatch, "not on the match screen")
        var changed: UUID?
        await until("full time on both", seconds: 200) {
            if y.myStop != nil {
                if changed == nil, guest.liveMatch?.paused.minute == 46, let club = guest.userClub, let sub = club.tactics.substitutes.last {
                    guest.swapIntoStartingXI(playerId: sub, replacing: club.tactics.startingXI[10])
                    changed = sub
                }
                y.carryOn()
            }
            if x.myStop != nil { x.carryOn() }
            return !x.isUnderway && !y.isUnderway
        }
        let first = host.season.fixtures.first { $0.id == id }, second = guest.season.fixtures.first { $0.id == id }
        expect(first?.isPlayed == true && second?.isPlayed == true, "the result was not written")
        expect(first?.result?.scoreLine == second?.result?.scoreLine, "two different results")
        guard let changed else { fail("no half-time") }
        expect(first?.result?.playerRatings[changed] != nil, "the guest's substitute never came on")
        step("full time \(first?.result?.scoreLine ?? "?")")
    }

    @MainActor
    private static func checkDuel() async {
        step("a 1v1")
        let host = GameState.makeFreshWorld(), guest = host.makeSnapshot()
        for game in [host, guest] { game.savesDisabled = true; game.duelFriendId = UUID() }
        let rooms = RoomManager.localPair()
        let a = MatchCoordinator(room: rooms.host, gameState: host)
        let b = MatchCoordinator(room: rooms.guest, gameState: guest)
        await until("the clubs loaded") { !a.clubs.isEmpty && !b.clubs.isEmpty }
        // Both may pick the same club.
        for side in [a, b] {
            guard let best = side.clubs.max(by: { $0.reputation < $1.reputation }) else { fail("no clubs to pick") }
            side.selectClub(best)
        }
        await until("the picks arrived") { a.opponentClub != nil && b.opponentClub != nil }
        for _ in 1...2 {
            a.setReady()
            b.setReady()
            await until("match day") { host.currentScreen == .matchDay && guest.currentScreen == .matchDay }
            guard let id = host.todaysUserFixture?.id, guest.todaysUserFixture?.id == id else { fail("no common match") }
            await playLinked(host, guest, id)
        }
    }

    private static func sign(_ id: UUID, for game: GameState) {
        guard let i = game.clubs.firstIndex(where: { $0.id == game.userClubId }),
              let player = game.freeAgents.first(where: { $0.id == id }) else { fail("no free agent") }
        game.freeAgents.removeAll { $0.id == id }
        game.clubs[i].players.append(player)
    }

    private static func played(_ game: GameState, _ club: UUID) -> Int {
        game.season.fixtures.filter { $0.isPlayed && $0.involves(clubId: club) }.count
    }

    @MainActor
    private static func until(_ what: String, seconds: Double = 120, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { fail("never happened: \(what)") }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Waits until both tell the same story, and names what differs if not.
    @MainActor
    private static func settle(_ a: GameState, _ b: GameState) async {
        let end = Date().addingTimeInterval(20)
        while let problem = difference(a, b) {
            if Date() > end { fail("the two worlds differ: \(problem)") }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private static func difference(_ a: GameState, _ b: GameState) -> String? {
        if a.season.currentDate != b.season.currentDate { return "date \(a.season.currentDate) / \(b.season.currentDate)" }
        if a.season.currentWeek != b.season.currentWeek { return "week" }
        let first = Dictionary(a.season.fixtures.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        if first.count != b.season.fixtures.count { return "fixtures \(first.count) / \(b.season.fixtures.count)" }
        for f in b.season.fixtures {
            guard let other = first[f.id] else { return "a fixture only one has (\(f.competition) \(f.date))" }
            if other.isPlayed != f.isPlayed || other.result?.scoreLine != f.result?.scoreLine { return "a result in \(f.competition) on \(f.date)" }
        }
        var homes: [UUID: UUID] = [:]
        for club in a.clubs {
            for p in club.players { if homes.updateValue(club.id, forKey: p.id) != nil { return "\(p.fullName) has two clubs" } }
        }
        var count = 0
        for club in b.clubs {
            for p in club.players {
                count += 1
                if homes[p.id] != club.id { return "\(p.fullName) is at \(club.name) for one only" }
            }
            if let other = a.club(withId: club.id), other.finances.balance != club.finances.balance {
                return "money of \(club.name): \(other.finances.balance) / \(club.finances.balance)"
            }
        }
        if count != homes.count { return "players \(homes.count) / \(count)" }
        if Set(a.freeAgents.map(\.id)) != Set(b.freeAgents.map(\.id)) { return "free agents" }
        return nil
    }
}
