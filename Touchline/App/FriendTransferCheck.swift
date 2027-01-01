import Foundation

/// Plays both sides of a shared world's transfer talks on one device, passing
/// each move across the way the server does. Runs only with -uitest-friend.
extension UITestHarness {

    static var checksFriends: Bool { ProcessInfo.processInfo.arguments.contains("-uitest-friend") }

    private static func step(_ name: String) { NSLog("FRIEND CHECK: %@", name) }

    /// The seller's side with a fresh bid waiting, once every check passed.
    /// Runs behind the splash: done before the first frame, it takes long
    /// enough for iOS to end the launch.
    @MainActor
    static func makeFriendState() async -> GameState {
        // Lets the splash draw first.
        try? await Task.sleep(for: .milliseconds(500))
        step("building the world")
        let buyer = await Task.detached(priority: .userInitiated) { GameState.makeFreshWorld() }.value
        let sides = buyer.clubs.filter { $0.leagueTier == .eng1 }.sorted { $0.reputation > $1.reputation }
        guard sides.count > 3 else { fail("no clubs") }
        // Clubs of the same standing, so no player refuses the move.
        let mine = sides[0].id, theirs = sides[1].id
        let seller = clone(buyer)
        enter(buyer, club: mine, friend: theirs, turn: true)
        enter(seller, club: theirs, friend: mine, turn: false)
        guard buyer.isTransferWindowOpen else { fail("window closed on \(buyer.season.currentDate)") }
        if let i = buyer.clubs.firstIndex(where: { $0.id == mine }) {
            buyer.clubs[i].finances.transferBudget = 900_000_000
            buyer.clubs[i].finances.balance = 900_000_000
            buyer.clubs[i].finances.wageBudget = 50_000_000
        }
        seller.adoptSharedWorld(clone(buyer))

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
        seller.adoptSharedWorld(clone(buyer))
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
        seller.adoptSharedWorld(clone(buyer))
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

        // Out of turn, nothing that changes the world goes through.
        expect(seller.negotiateTransferFee(playerId: star.id, fee: 1).kind == .rejected, "a bid went in out of turn")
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

    private static func enter(_ state: GameState, club: UUID, friend: UUID, turn: Bool) {
        state.gameMode = .manageClub
        state.sharedWorldId = "friend-check"
        state.sharedWorldOpponentClubId = friend
        state.sharedWorldHoldsTurn = turn
        state.takeOverExistingClub(clubId: club)
        state.beginCareer(challenge: nil, ironman: false)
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
