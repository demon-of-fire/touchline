import Foundation

/// What one player changed since the last exchange: their own club in full,
/// and what their dealings and matches did to everyone else. Sent within
/// seconds, so both players can work at the same time.
struct WorldPatch: Codable {
    struct Move: Codable {
        var player: Player
        /// Nil for a free agent.
        var to: UUID?
    }
    struct Money: Codable {
        var clubId: UUID
        var balance: Int
        var budget: Int
    }

    var seq = 0
    /// The last change received from the other player.
    var ack = 0
    var club: Club
    var moves: [Move] = []
    /// Players who left the game.
    var gone: [UUID] = []
    var money: [Money] = []
    var records: [TransferRecord] = []
    var installments: [TransferInstallment] = []
    /// Matches this player has played, and the clubs they met.
    var fixtures: [Fixture] = []
    var opponents: [Club] = []
}

extension GameState {

    /// The changes since `agreed`, or nil when there are none (unless `always`).
    func changes(since agreed: GameState, always: Bool = false) -> WorldPatch? {
        guard let uid = userClubId, let mine = userClub, let before = agreed.club(withId: uid) else { return nil }
        var patch = WorldPatch(club: mine)
        var added: [(Player, UUID)] = []
        var removed: [UUID] = []
        for club in clubs {
            guard let old = club.id == uid ? before : agreed.club(withId: club.id) else { continue }
            let was = old.players.map(\.id), now = club.players.map(\.id)
            guard was != now else { continue }
            let wasSet = Set(was), nowSet = Set(now)
            added += club.players.filter { !wasSet.contains($0.id) }.map { ($0, club.id) }
            removed += was.filter { !nowSet.contains($0) }
            if club.id != uid {
                patch.money.append(.init(clubId: club.id, balance: club.finances.balance - old.finances.balance,
                                         budget: club.finances.transferBudget - old.finances.transferBudget))
            }
        }
        patch.moves = added.map { .init(player: $0.0, to: $0.1) }
        let rehomed = Set(added.map { $0.0.id })
        for id in removed where !rehomed.contains(id) {
            if let free = freeAgents.first(where: { $0.id == id }) { patch.moves.append(.init(player: free, to: nil)) } else { patch.gone.append(id) }
        }
        let oldRecords = Set(agreed.transferHistory.map(\.id))
        patch.records = transferHistory.filter { !oldRecords.contains($0.id) }
        let oldInstallments = Set(agreed.transferInstallments.map(\.id))
        patch.installments = transferInstallments.filter { !oldInstallments.contains($0.id) }
        let oldResults = Set(agreed.season.fixtures.lazy.filter(\.isPlayed).map(\.id))
        patch.fixtures = season.fixtures.filter { $0.isPlayed && $0.involves(clubId: uid) && !oldResults.contains($0.id) }
        patch.opponents = patch.fixtures
            .map { $0.homeClubId == uid ? $0.awayClubId : $0.homeClubId }
            .filter { $0 != sharedOpponentId }
            .compactMap { club(withId: $0) }
        if !always, mine == before, patch.moves.isEmpty, patch.gone.isEmpty, patch.records.isEmpty,
           patch.installments.isEmpty, patch.fixtures.isEmpty { return nil }
        return patch
    }

    /// Takes in the other player's changes. `contested` are players both
    /// signed at the same moment: they stay where they are.
    func apply(_ patch: WorldPatch, contested: Set<UUID> = []) {
        let friend = patch.club.id
        let position = Dictionary(clubs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        for opponent in patch.opponents where opponent.id != userClubId {
            guard let i = position[opponent.id] else { continue }
            clubs[i] = opponent
            clubs[i].isUserClub = false
        }
        let moving = Set(patch.moves.map(\.player.id)).union(patch.gone).subtracting(contested)
        if !moving.isEmpty {
            for i in clubs.indices where clubs[i].id != friend && clubs[i].players.contains(where: { moving.contains($0.id) }) {
                clubs[i].players.removeAll { moving.contains($0.id) }
                clubs[i].ensureTacticalIntegrity()
            }
            freeAgents.removeAll { moving.contains($0.id) }
        }
        for move in patch.moves where !contested.contains(move.player.id) && move.to != friend {
            if let to = move.to {
                guard let i = position[to] else { continue }
                clubs[i].players.append(move.player)
                clubs[i].ensureTacticalIntegrity()
            } else {
                freeAgents.append(move.player)
            }
        }
        for money in patch.money where money.clubId != friend {
            guard let i = position[money.clubId] else { continue }
            clubs[i].finances.balance += money.balance
            clubs[i].finances.transferBudget += money.budget
        }
        if let i = position[friend] {
            clubs[i] = patch.club
            clubs[i].isUserClub = false
            clubs[i].players.removeAll { contested.contains($0.id) }
            clubs[i].ensureTacticalIntegrity()
        }
        dropDuplicates(of: friend, keeping: userClubId)

        let records = Set(transferHistory.map(\.id))
        transferHistory += patch.records.filter { !records.contains($0.id) && !contested.contains($0.playerId) }
        let installments = Set(transferInstallments.map(\.id))
        transferInstallments += patch.installments.filter { !installments.contains($0.id) && !contested.contains($0.playerId) }
        for played in patch.fixtures {
            guard let i = season.fixtures.firstIndex(where: { $0.id == played.id }), !season.fixtures[i].isPlayed else { continue }
            season.fixtures[i] = played
        }
    }

    /// Repeats dealings the other player had not seen when they sent their
    /// club, so a sale to them is not undone by an older copy of it.
    func reapply(_ patch: WorldPatch, to friend: UUID) {
        guard let i = clubs.firstIndex(where: { $0.id == friend }) else { return }
        for move in patch.moves {
            clubs[i].players.removeAll { $0.id == move.player.id }
            if move.to == friend { clubs[i].players.append(move.player) }
        }
        for money in patch.money where money.clubId == friend {
            clubs[i].finances.balance += money.balance
            clubs[i].finances.transferBudget += money.budget
        }
        clubs[i].ensureTacticalIntegrity()
    }

    /// Gives up a player the friend signed at the same moment, for his price.
    func giveUpSigning(_ playerId: UUID) {
        guard let uid = userClubId, let i = clubs.firstIndex(where: { $0.id == uid }) else { return }
        let name = playerName(for: playerId)
        clubs[i].players.removeAll { $0.id == playerId }
        clubs[i].ensureTacticalIntegrity()
        if let r = transferHistory.lastIndex(where: { $0.playerId == playerId && $0.toClubId == uid }) {
            clubs[i].finances.balance += transferHistory[r].fee
            clubs[i].finances.transferBudget += transferHistory[r].fee
            transferHistory.remove(at: r)
        }
        transferInstallments.removeAll { $0.playerId == playerId && $0.payerClubId == uid }
        addNews(headline: "\(name) Chooses Your Friend's Club",
                body: "You both signed \(name) at the same moment and he went to your friend. Your money is back in the budget.",
                category: .transfer, sender: "Director of Football")
    }
}
