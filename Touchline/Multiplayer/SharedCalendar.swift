import Foundation

/// What the host's device has already played: the guest's device plays the
/// same days for its own club and reads every result and draw from here.
struct KnownWorld {
    let world: GameState
    private let results: [String: Fixture]
    private let competitions: [EuropeanCompetitionState]

    init(_ world: GameState) {
        self.world = world
        results = Dictionary(world.season.fixtures.filter(\.isPlayed).map { (Self.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        competitions = world.europeanCompetitions
    }

    /// Ids differ when a tie was drawn on both devices, so a fixture is
    /// known by who plays whom, when and in what.
    private static func key(_ f: Fixture) -> String {
        "\(f.homeClubId)|\(f.awayClubId)|\(f.matchWeek)|\(f.competition)"
    }

    func result(of fixture: Fixture) -> MatchResult? { results[Self.key(fixture)]?.result }

    /// The competition after `week`, if the host has played that round.
    func europe(_ competition: EuropeanCompetitionState, week: Int) -> EuropeanCompetitionState? {
        competitions.first { candidate in
            guard candidate.competition == competition.competition else { return false }
            let round = candidate.fixtures.filter { $0.matchweek == week }
            return !round.isEmpty && round.allSatisfy(\.isPlayed)
        }
    }

    /// The entrants in the order the host drew them, two by two.
    func draw(cup: String, week: Int, entrants: [UUID]) -> [UUID]? {
        let pool = Set(entrants)
        var order: [UUID] = []
        for f in world.season.fixtures where f.competition == cup && f.matchWeek == week
            && pool.contains(f.homeClubId) && pool.contains(f.awayClubId) {
            order += [f.homeClubId, f.awayClubId]
        }
        return Set(order).count == order.count && order.count >= pool.count - 1 && !order.isEmpty ? order : nil
    }
}

/// The calendar of a shared world. It moves for both players at once and
/// stops when either has a match; they play their matches at the same time.
extension GameState {

    /// Writes the host's result for a match between two other clubs.
    func takeKnownResult(_ id: UUID) -> Bool {
        guard let known, let idx = season.fixtures.firstIndex(where: { $0.id == id }),
              !season.fixtures[idx].isPlayed, let result = known.result(of: season.fixtures[idx]) else { return false }
        season.fixtures[idx].isPlayed = true
        season.fixtures[idx].result = result
        return true
    }

    /// A club with a match to play before the calendar can go on.
    func hasMatchDue(_ clubId: UUID?) -> Bool {
        guard let clubId, let next = season.nextFixture(forClub: clubId) else { return false }
        return next.date <= season.currentDate
    }

    /// Moves on one day, or a week when neither player has a match in it.
    /// Returns true when the calendar has to stop.
    private func sharedCalendarStep() -> Bool {
        if isEndOfSeason { return true }
        let players = [userClubId, sharedOpponentId].compactMap { $0 }
        for id in players { healOverdueUserFixture(of: id) }
        scheduleUserEuropeanTies()
        let coming = players.compactMap { season.nextFixture(forClub: $0) }
        if let due = coming.filter({ $0.date <= season.currentDate }).min(by: { $0.matchWeek < $1.matchWeek }) {
            season.currentWeek = due.matchWeek
            activeMatchFixtureId = todaysUserFixture?.id
            return true
        }
        // Nobody can sit at the phones for the same fifteen hours, so the
        // last day of a window plays itself.
        if deadlineDayDue { playWholeDeadlineDay() }

        let nextWeek = coming.map(\.matchWeek).min()
        if let nextWeek, nextWeek <= season.currentWeek,
           let today = Self.dayFormatter.date(from: season.currentDate),
           let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today) {
            season.currentDate = Self.dayFormatter.string(from: tomorrow)
            restForADay()
            simulateDueWeeks(excludingUserMatch: true)
            settlePendingPreseasonCups()
            return false
        }
        // The week ends on the day it was played, as in a career alone.
        let day = season.currentDate, week = season.currentWeek
        let playedToday = season.fixtures.contains { f in
            f.isPlayed && f.matchWeek == week && f.date == day && players.contains { f.involves(clubId: $0) }
        }
        advanceWeek()
        if playedToday, !isEndOfSeason, day < season.currentDate { season.currentDate = day }
        return isEndOfSeason
    }

    /// To the next match of either player, the end of the season, or the
    /// first day of the next one.
    func advanceSharedWorld() {
        if isEndOfSeason {
            startNewSeason()
            return
        }
        for _ in 0..<500 where sharedCalendarStep() { return }
    }

    /// Plays the days the host has just played for this player's own club
    /// (training, the board, bids, contracts), then takes the host's world
    /// for everything both share. `agreed` is the world both had before.
    func catchUp(with host: GameState, agreed: GameState) {
        guard let uid = userClubId else { return }
        known = KnownWorld(host)
        defer { known = nil }
        if host.season.year != season.year {
            startNewSeason()
        } else {
            for idx in clubs.indices where clubs[idx].id != uid {
                if let theirs = host.club(withId: clubs[idx].id) { clubs[idx] = theirs }
            }
            dropDuplicates(of: uid)
            for _ in 0..<500 {
                if sharedCalendarStep() { break }
                if !host.isEndOfSeason, season.currentDate > host.season.currentDate { break }
            }
        }
        adoptSharedWorld(host, agreed: agreed)
    }

    /// A player belongs to one club: removes `clubId`'s players from every
    /// other club and from the free agents, except a club named in `keeping`.
    func dropDuplicates(of clubId: UUID, keeping: UUID? = nil) {
        guard let squad = club(withId: clubId).map({ Set($0.players.map(\.id)) }) else { return }
        for idx in clubs.indices where clubs[idx].id != clubId && clubs[idx].id != keeping {
            guard clubs[idx].players.contains(where: { squad.contains($0.id) }) else { continue }
            clubs[idx].players.removeAll { squad.contains($0.id) }
            clubs[idx].ensureTacticalIntegrity()
        }
        if freeAgents.contains(where: { squad.contains($0.id) }) { freeAgents.removeAll { squad.contains($0.id) } }
    }
}
