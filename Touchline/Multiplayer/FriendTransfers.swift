import Foundation

/// Transfers between the two people in a shared world. The computer never
/// answers for a club a person runs: the bid goes to their device, and they
/// accept it, name a price or refuse. Nothing moves until they have agreed.
///
/// Both devices keep a copy of the offer under the same id. Every change
/// raises `friendRevision` and is sent over; the newer copy wins.
extension GameState {

    /// True for a deal with the other player's club.
    func isFriendOffer(_ offer: TransferOffer) -> Bool {
        guard let friend = sharedOpponentId else { return false }
        return offer.fromClubId == friend || offer.toClubId == friend
    }

    /// Deals change both clubs, so both players have to be connected.
    var waitsForFriendTurn: Bool { sharedWorldId != nil && !sharedWorldHoldsTurn }

    static let notYourTurn = "Your friend is not connected. You can finish this when you are both in the world."

    func userOpponentOwns(_ playerId: UUID) -> Bool {
        sharedOpponentId.flatMap { club(withId: $0) }?.player(withId: playerId) != nil
    }

    /// True when the next move in this deal is the user's.
    func isMyMove(_ offer: TransferOffer) -> Bool {
        guard offer.isLive else { return false }
        return offer.isIncoming ? offer.status == .pending : offer.status != .pending
    }

    // MARK: - Sending

    private func commitFriendOffer(at idx: Int) {
        pendingTransferOffers[idx].friendRevision += 1
        pendingTransferOffers[idx].weeksUntilResponse = 0
        let offer = pendingTransferOffers[idx]
        let world = worldCoordinator
        Task { @MainActor in world?.sendOffer(offer) }
    }

    /// The signing itself is in the world, so the other player gets that too.
    private func shareCompletedDeal() {
        let world = worldCoordinator
        Task { @MainActor in world?.shareWorld() }
    }

    private func dealText(_ offer: TransferOffer, fee: Int) -> String {
        if offer.isLoan, let terms = offer.loanProposal { return loanText(terms) }
        let swap = offer.swapPlayerId.map { " plus \(playerName(for: $0))" } ?? ""
        return Self.dealStructureText(fee: fee, installments: offer.installments,
                                      sellOnPercent: offer.sellOnPercent, addOn: offer.addOnAmount) + swap
    }

    /// The deal as it stands: the asking price once one has been named.
    func friendDealText(_ offer: TransferOffer) -> String {
        dealText(offer, fee: offer.status == .counterOffer ? offer.counterFee ?? offer.fee : offer.fee)
    }

    func loanText(_ terms: LoanProposal) -> String {
        var parts = ["\(terms.wageShare)% of his wages"]
        if terms.fee > 0 { parts.append("a \(Player.formatCurrency(terms.fee)) loan fee") }
        if terms.role != .squad { parts.append("a place as a \(terms.role.rawValue.lowercased())") }
        if terms.recallClause { parts.append("a January recall") }
        switch terms.terms {
        case .plain: break
        case .option: parts.append("an option to buy at \(Player.formatCurrency(terms.purchaseFee))")
        case .obligation: parts.append("an obligation to buy at \(Player.formatCurrency(terms.purchaseFee))")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: - Buying

    /// Puts a bid (new or revised) to the other player.
    func bidToFriend(player: Player, seller: Club, buyer: Club, fee: Int, installments: Int,
                     sellOnPercent: Int, addOn: Int, swapPlayerId: UUID?) -> NegotiationReply {
        if waitsForFriendTurn { return NegotiationReply(.rejected, Self.notYourTurn) }
        if let signingBan { return NegotiationReply(.walkedAway, signingBan) }
        if let refusal = refusalToJoin(player: player, buyer: buyer, seller: seller) {
            return NegotiationReply(.walkedAway, refusal)
        }
        if let swapPlayerId, let problem = swapProblem(swapPlayerId, seller: seller) {
            return NegotiationReply(.rejected, problem)
        }
        let parts = max(1, min(4, installments))
        let fee = max(0, fee), addOn = max(0, addOn), sellOn = max(0, min(40, sellOnPercent))
        let upfront = parts == 1 ? fee : fee - (fee / parts) * (parts - 1)
        guard upfront <= buyer.finances.transferBudget else {
            return NegotiationReply(.rejected, "The first payment of \(Player.formatCurrency(upfront)) is more than your transfer budget of \(Player.formatCurrency(buyer.finances.transferBudget)).")
        }

        let idx: Int
        if let existing = liveTalksIndex(for: player.id) {
            idx = existing
            let offer = pendingTransferOffers[idx]
            if offer.status == .personalTerms {
                return NegotiationReply(.feeAgreed, "The fee is already agreed. Now agree personal terms with \(player.fullName).")
            }
            let sameTerms = parts <= offer.installments && sellOn >= offer.sellOnPercent
                && addOn >= offer.addOnAmount && swapPlayerId == offer.swapPlayerId
            if offer.status == .counterOffer, sameTerms, let asked = offer.counterFee, fee >= asked {
                agreeFriendPrice(at: idx, fee: fee)
                return NegotiationReply(.feeAgreed, "You met \(seller.name)'s price of \(Player.formatCurrency(asked)). Now agree personal terms with \(player.fullName).")
            }
        } else {
            pendingTransferOffers.append(TransferOffer(playerId: player.id, fromClubId: seller.id, toClubId: buyer.id,
                                                       fee: fee, createdDate: season.currentDate))
            idx = pendingTransferOffers.count - 1
        }
        pendingTransferOffers[idx].fee = fee
        pendingTransferOffers[idx].askingPrice = player.value
        pendingTransferOffers[idx].installments = parts
        pendingTransferOffers[idx].sellOnPercent = sellOn
        pendingTransferOffers[idx].addOnAmount = addOn
        pendingTransferOffers[idx].swapPlayerId = swapPlayerId
        pendingTransferOffers[idx].counterFee = nil
        pendingTransferOffers[idx].status = .pending
        commitFriendOffer(at: idx)
        return NegotiationReply(.sent, "Your bid of \(dealText(pendingTransferOffers[idx], fee: fee)) is with your friend at \(seller.name). You will see their answer here.")
    }

    private func agreeFriendPrice(at idx: Int, fee: Int) {
        pendingTransferOffers[idx].fee = fee
        pendingTransferOffers[idx].counterFee = nil
        pendingTransferOffers[idx].status = .personalTerms
        pendingTransferOffers[idx].negotiationRound = 0
        markOfferMailRead(offerId: pendingTransferOffers[idx].id)
        commitFriendOffer(at: idx)
    }

    /// The buyer takes the price or loan terms the other player named.
    func acceptFriendCounter(offerId: UUID) -> Bool {
        guard let idx = pendingTransferOffers.firstIndex(where: { $0.id == offerId }),
              pendingTransferOffers[idx].status == .counterOffer, !pendingTransferOffers[idx].isIncoming else { return false }
        if pendingTransferOffers[idx].isLoan { return completeFriendLoan(offerId: offerId) }
        guard let asked = pendingTransferOffers[idx].counterFee else { return false }
        agreeFriendPrice(at: idx, fee: asked)
        return true
    }

    /// Tells the other player how talks with the player himself ended.
    func reportFriendTalks(offerId: UUID?) {
        guard let offerId, let idx = pendingTransferOffers.firstIndex(where: { $0.id == offerId }),
              isFriendOffer(pendingTransferOffers[idx]), !pendingTransferOffers[idx].isLive else { return }
        commitFriendOffer(at: idx)
        if pendingTransferOffers[idx].status == .completed { shareCompletedDeal() }
    }

    // MARK: - Selling

    /// The user agrees to the other player's bid or loan request.
    func acceptFriendBid(offerId: UUID) {
        guard let idx = friendBidIndex(offerId), let player = sellablePlayer(for: idx) else { return }
        let offer = pendingTransferOffers[idx]
        pendingTransferOffers[idx].status = offer.isLoan ? .accepted : .personalTerms
        pendingTransferOffers[idx].counterFee = nil
        markOfferMailRead(offerId: offerId)
        commitFriendOffer(at: idx)
        let buyer = club(withId: offer.toClubId)?.name ?? "The buyer"
        addNews(headline: "Bid Accepted for \(player.fullName)",
                body: offer.isLoan ? "You agreed to lend \(player.fullName) to \(buyer)."
                    : "You accepted \(friendDealText(offer)) from \(buyer). \(player.fullName) now talks to them about his contract.",
                category: .transfer, sender: "Director of Football", transferOfferId: offerId)
    }

    /// The user names the price it would take.
    func counterFriendBid(offerId: UUID, askingFee: Int) {
        guard let idx = friendBidIndex(offerId), !pendingTransferOffers[idx].isLoan, sellablePlayer(for: idx) != nil else { return }
        pendingTransferOffers[idx].counterFee = max(pendingTransferOffers[idx].fee, askingFee)
        pendingTransferOffers[idx].status = .counterOffer
        markOfferMailRead(offerId: offerId)
        commitFriendOffer(at: idx)
    }

    /// Either player ends the talks.
    func endFriendTalks(offerId: UUID) {
        guard let idx = pendingTransferOffers.firstIndex(where: { $0.id == offerId }),
              pendingTransferOffers[idx].isLive else { return }
        let refusing = pendingTransferOffers[idx].isIncoming && pendingTransferOffers[idx].status == .pending
        pendingTransferOffers[idx].status = refusing ? .rejected : .withdrawn
        markOfferMailRead(offerId: offerId)
        commitFriendOffer(at: idx)
    }

    private func friendBidIndex(_ id: UUID) -> Int? {
        pendingTransferOffers.firstIndex { $0.id == id && $0.isIncoming && $0.status == .pending }
    }

    /// The player, if he is still the user's to sell. Ends the talks if not.
    private func sellablePlayer(for idx: Int) -> Player? {
        let offer = pendingTransferOffers[idx]
        if isTransferWindowOpen, let club = userClub, club.players.count > 16,
           let player = club.player(withId: offer.playerId), !player.isOnLoan { return player }
        let why = !isTransferWindowOpen ? "The transfer window has closed."
            : (userClub?.players.count ?? 0) <= 16 ? "Your squad is too small to let anyone go." : "He is no longer yours to sell."
        pendingTransferOffers[idx].status = .withdrawn
        commitFriendOffer(at: idx)
        addNews(headline: "Talks Over for \(playerName(for: offer.playerId))", body: why,
                category: .transfer, sender: "Director of Football")
        return nil
    }

    // MARK: - Loans

    /// Asks the other player to lend someone.
    func requestFriendLoan(player: Player, parent: Club, borrower: Club, _ terms: LoanProposal) -> LoanReply {
        if waitsForFriendTurn { return .refused(Self.notYourTurn) }
        if let problem = loanProblem(player: player, borrower: borrower, terms) { return .refused(problem) }
        let idx: Int
        if let existing = pendingTransferOffers.firstIndex(where: {
            $0.playerId == player.id && $0.isLoan && !$0.isIncoming && $0.isLive
        }) {
            idx = existing
            if pendingTransferOffers[idx].status == .counterOffer, pendingTransferOffers[idx].loanProposal == terms {
                return completeFriendLoan(offerId: pendingTransferOffers[idx].id)
                    ? .agreed("Deal done. \(player.fullName) joins on loan.") : .refused("The deal fell through.")
            }
        } else {
            pendingTransferOffers.append(TransferOffer(playerId: player.id, fromClubId: parent.id, toClubId: borrower.id,
                                                       fee: 0, isLoan: true, createdDate: season.currentDate))
            idx = pendingTransferOffers.count - 1
        }
        pendingTransferOffers[idx].fee = terms.fee
        pendingTransferOffers[idx].offeredWage = player.wage * terms.wageShare / 100
        pendingTransferOffers[idx].loanProposal = terms
        pendingTransferOffers[idx].status = .pending
        commitFriendOffer(at: idx)
        return .sent("Your request is with your friend at \(parent.name): \(loanText(terms)). Their answer comes to your inbox.")
    }

    /// The user names the terms for lending a player to the other player.
    func counterFriendLoan(offerId: UUID, _ terms: LoanProposal) -> LoanReply {
        guard let idx = friendBidIndex(offerId), let player = sellablePlayer(for: idx) else {
            return .refused("That request is no longer open.")
        }
        pendingTransferOffers[idx].fee = terms.fee
        pendingTransferOffers[idx].offeredWage = player.wage * terms.wageShare / 100
        pendingTransferOffers[idx].loanProposal = terms
        pendingTransferOffers[idx].status = .counterOffer
        markOfferMailRead(offerId: offerId)
        commitFriendOffer(at: idx)
        return .sent("Your terms are with your friend: \(loanText(terms)).")
    }

    private func loanProblem(player: Player, borrower: Club, _ terms: LoanProposal) -> String? {
        if let signingBan { return signingBan }
        if !isTransferWindowOpen { return "Loans can only be agreed while a transfer window is open." }
        if terms.fee > borrower.finances.transferBudget {
            return "The \(Player.formatCurrency(terms.fee)) loan fee is beyond your transfer budget."
        }
        if borrower.totalWeeklyWageBill + player.wage * terms.wageShare / 100 > wageCeiling(for: borrower) {
            return "Paying \(terms.wageShare)% of his wages would take the wage bill far beyond the board's recommendation."
        }
        if terms.terms == .obligation, terms.purchaseFee > borrower.finances.balance + borrower.finances.transferBudget {
            return "You could not afford the \(Player.formatCurrency(terms.purchaseFee)) obligation to buy him."
        }
        return nil
    }

    /// The borrower completes a loan both players have agreed.
    @discardableResult
    func completeFriendLoan(offerId: UUID) -> Bool {
        guard !waitsForFriendTurn,
              let idx = pendingTransferOffers.firstIndex(where: { $0.id == offerId }),
              !pendingTransferOffers[idx].isIncoming, pendingTransferOffers[idx].isLive,
              let terms = pendingTransferOffers[idx].loanProposal else { return false }
        let offer = pendingTransferOffers[idx]
        let purchase = terms.terms == .plain ? nil : terms.purchaseFee
        var problem: String?
        if let to = clubs.firstIndex(where: { $0.id == offer.toClubId }),
           let from = clubs.firstIndex(where: { $0.id == offer.fromClubId }),
           let player = clubs[from].player(withId: offer.playerId), !player.isOnLoan {
            problem = loanProblem(player: player, borrower: clubs[to], terms)
            if problem == nil, moveOnLoan(playerId: player.id, fromIdx: from, toIdx: to, wageShare: terms.wageShare, fee: terms.fee,
                                          buyOption: terms.terms == .option ? purchase : nil,
                                          obligation: terms.terms == .obligation ? purchase : nil) {
                if let i = clubs[to].players.firstIndex(where: { $0.id == player.id }) {
                    clubs[to].players[i].loan?.promisedRole = terms.role.rawValue
                    clubs[to].players[i].loan?.recallClause = terms.recallClause
                    // Read first: reading the clubs while writing to them is a crash.
                    let appearances = clubs[to].players[i].seasonStats.appearances
                    clubs[to].players[i].loan?.appsAtStart = appearances
                }
                clubs[to].ensureTacticalIntegrity()
                pendingTransferOffers[idx].status = .completed
                markOfferMailRead(offerId: offerId)
                commitFriendOffer(at: idx)
                shareCompletedDeal()
                addNews(headline: "\(player.fullName) Arrives on Loan",
                        body: "\(player.fullName) joins from \(clubs[from].name) until the end of the season: \(loanText(terms)).",
                        category: .transfer, sender: "Director of Football")
                return true
            }
        }
        pendingTransferOffers[idx].status = .withdrawn
        commitFriendOffer(at: idx)
        addNews(headline: "Loan for \(playerName(for: offer.playerId)) Falls Through",
                body: problem ?? "He is no longer available.", category: .transfer, sender: "Director of Football")
        return false
    }

    // MARK: - Receiving

    /// Takes in the other player's move. Returns the line to show on screen,
    /// or nil when this device already knew.
    @MainActor
    func receiveFriendOffer(_ received: TransferOffer) -> String? {
        guard let me = userClubId, isFriendOffer(received),
              received.toClubId == me || received.fromClubId == me else { return nil }
        var offer = received
        offer.isIncoming = offer.toClubId != me
        if let idx = pendingTransferOffers.firstIndex(where: { $0.id == offer.id }) {
            guard friendOffer(offer, replaces: pendingTransferOffers[idx]) else { return nil }
            pendingTransferOffers[idx] = offer
        } else {
            // Talks this device has already forgotten stay forgotten.
            guard offer.isLive else { return nil }
            pendingTransferOffers.append(offer)
        }
        markOfferMailRead(offerId: offer.id)

        let name = playerName(for: offer.playerId)
        let other = club(withId: offer.isIncoming ? offer.toClubId : offer.fromClubId)?.name ?? "Your friend"
        let deal = friendDealText(offer)
        let headline: String
        let body: String
        switch (offer.isIncoming, offer.status) {
        case (true, .pending):
            headline = offer.isLoan ? "\(other) Want \(name) on Loan" : "\(other) Bid for \(name)"
            body = "Your friend offers \(deal). Accept it, name your terms or refuse."
        case (true, .completed):
            headline = "\(name) Joins \(other)"
            body = offer.isLoan ? "The loan is done: \(deal)." : "The deal is done: \(deal)."
            let parts = offer.installments
            seasonLedger?.playerSales += parts <= 1 ? offer.fee : offer.fee - (offer.fee / parts) * (parts - 1)
        case (true, .personalTerms), (true, .accepted):
            headline = "\(other) Meet Your Price for \(name)"
            body = "Your friend agreed to \(deal). \(name) now talks to them about his contract."
        case (true, _):
            headline = "\(other) End Talks for \(name)"
            body = "Your friend's deal for \(name) is off. He stays with you."
        case (false, .counterOffer):
            headline = offer.isLoan ? "\(other) Name Their Loan Terms for \(name)" : "\(other) Want More for \(name)"
            body = "Your friend asks for \(deal)."
        case (false, .personalTerms):
            headline = "\(other) Accept Your Bid for \(name)"
            body = "Your friend took \(deal). Agree a contract with \(name) to finish the deal."
        case (false, .accepted):
            // Goes straight through while both are connected.
            if !waitsForFriendTurn {
                return completeFriendLoan(offerId: offer.id) ? "\(name) joins you on loan from \(other)" : "The loan for \(name) fell through"
            }
            headline = "\(other) Agree to Lend \(name)"
            body = "Your friend took \(deal). Complete it when you are both connected."
        case (false, .rejected):
            headline = "\(other) Refuse to Sell \(name)"
            body = "Your friend turned down \(deal)."
        default:
            headline = "\(other) End Talks for \(name)"
            body = "Your friend pulled out of the deal for \(name)."
        }
        addNews(headline: headline, body: body, category: .transfer, sender: other, transferOfferId: offer.id)
        return "\(headline). \(body)"
    }

    /// Both devices reach the same answer when both players moved at once:
    /// a finished deal stands, then an ended one, then the buyer's version.
    private func friendOffer(_ new: TransferOffer, replaces old: TransferOffer) -> Bool {
        func rank(_ status: TransferOfferStatus) -> Int {
            status == .completed ? 2 : status == .rejected || status == .withdrawn ? 1 : 0
        }
        if old.status == .completed { return false }
        if new.friendRevision != old.friendRevision { return new.friendRevision > old.friendRevision }
        if rank(new.status) != rank(old.status) { return rank(new.status) > rank(old.status) }
        let same = new.status == old.status && new.fee == old.fee && new.counterFee == old.counterFee
        return !same && old.isIncoming
    }

    /// Live talks end when the window shuts.
    func closeFriendTalksWithWindow() {
        guard sharedOpponentId != nil, !isTransferWindowOpen else { return }
        for idx in pendingTransferOffers.indices
            where pendingTransferOffers[idx].isLive && isFriendOffer(pendingTransferOffers[idx]) {
            pendingTransferOffers[idx].status = .withdrawn
            commitFriendOffer(at: idx)
            addNews(headline: "Window Closes on \(playerName(for: pendingTransferOffers[idx].playerId))",
                    body: "You and your friend did not finish the deal in time.", category: .transfer, sender: "Director of Football")
        }
    }

    // MARK: - What the friend has been doing

    /// Puts the friend's signings, sales and results in the inbox after their turn.
    /// Returns the biggest headline, to show at once.
    @discardableResult
    func reportFriendNews(knownMoves: Set<UUID>, knownResults: Set<UUID>) -> String? {
        guard let friend = sharedOpponentId, let friendClub = club(withId: friend) else { return nil }
        var top: String?
        let talkedAbout = Set(pendingTransferOffers.filter { isFriendOffer($0) }.map(\.playerId))
        let moves = transferHistory.filter {
            !knownMoves.contains($0.id) && ($0.toClubId == friend || $0.fromClubId == friend) && !talkedAbout.contains($0.playerId)
        }
        for move in moves.suffix(8) {
            let buying = move.toClubId == friend
            let price = move.fee > 0 ? " for \(Player.formatCurrency(move.fee))" : move.isLoan ? "" : " on a free transfer"
            let verb = buying ? (move.isLoan ? "Borrow" : "Sign") : (move.isLoan ? "Lend Out" : "Sell")
            top = "\(friendClub.name) \(verb) \(move.playerName)\(price)"
            addNews(headline: "\(friendClub.name) \(verb) \(move.playerName)",
                    body: "Your friend's club \(buying ? "took him from \(move.fromClubName)" : "let him go to \(move.toClubName)")\(price).",
                    category: .transfer, sender: friendClub.name)
        }
        let results = season.fixtures.filter { $0.involves(clubId: friend) && !knownResults.contains($0.id) }
            .compactMap(\.result).sorted { $0.date < $1.date }
        for result in results.suffix(3) {
            let score = "\(club(withId: result.homeClubId)?.name ?? "Home") \(result.homeGoals)-\(result.awayGoals) \(club(withId: result.awayClubId)?.name ?? "Away")"
            addNews(headline: score, body: "Your friend's result in the \(result.competition).",
                    category: .result, sender: friendClub.name)
            top = "Full time: \(score)"
        }
        return top
    }
}
