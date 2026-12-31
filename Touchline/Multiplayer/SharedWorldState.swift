import Foundation

extension GameState {

    /// The other player's club, while a shared world is open.
    var sharedOpponentId: UUID? {
        sharedWorldId == nil ? nil : sharedWorldOpponentClubId
    }

    /// Run by a person, so the computer never trades its players.
    func isPlayerManaged(_ club: Club) -> Bool {
        club.isUserClub || club.id == sharedOpponentId
    }

    /// The other player has a match to play before the calendar can go on.
    /// On a day when both play, the player holding the turn goes first.
    var sharedOpponentIsDue: Bool {
        guard let sharedOpponentId,
              let theirs = season.nextFixture(forClub: sharedOpponentId),
              theirs.matchWeek <= season.currentWeek else { return false }
        if let userClubId, let mine = season.nextFixture(forClub: userClubId),
           mine.matchWeek <= season.currentWeek {
            return theirs.date <= season.currentDate && mine.date > season.currentDate
        }
        return true
    }

    /// Saves the career in memory, then puts the shared world in its place.
    @MainActor
    func openSharedWorld(id: String, world: GameState) {
        if sharedWorldId == nil { try? SaveManager.shared.autoSaveNow(gameState: self) }
        let screen = currentScreen
        liveMatch = nil
        replaceContents(with: world)
        currentScreen = screen
        sharedWorldId = id
        sharedWorldOpponentClubId = world.sharedWorldOpponentClubId
        sharedWorldTurn = world.sharedWorldTurn
        sharedWorldHoldsTurn = world.sharedWorldHoldsTurn
    }

    /// Takes in the other player's copy. Everything both share is replaced;
    /// the inbox, bids, scouting and manager stay this player's own.
    @MainActor
    func adoptSharedWorld(_ world: GameState) {
        let tactics = userClub?.tactics
        let newSeason = world.season.year != season.year
        let knownMoves = Set(transferHistory.map(\.id))
        let knownResults = Set(season.fixtures.filter(\.isPlayed).map(\.id))
        clubs = world.clubs
        leagues = world.leagues
        season = world.season
        freeAgents = world.freeAgents
        transferHistory = world.transferHistory
        transferInstallments = world.transferInstallments
        europeanCompetitions = world.europeanCompetitions
        europeanMatchweek = world.europeanMatchweek
        europeanQualifiers = world.europeanQualifiers
        nationalTeams = world.nationalTeams
        internationalTournaments = world.internationalTournaments
        domesticCups = world.domesticCups
        rivalries = world.rivalries
        history = world.history
        pointsDeductions = world.pointsDeductions
        meritPaidLeagues = world.meritPaidLeagues
        centralInstalmentsPaid = world.centralInstalmentsPaid
        extras.restDaysTaken = world.extras.restDaysTaken
        activeMatchFixtureId = nil
        for idx in clubs.indices {
            clubs[idx].isUserClub = clubs[idx].id == userClubId
            guard clubs[idx].isUserClub else { continue }
            // Line-up changes made while waiting are kept.
            if let tactics { clubs[idx].tactics = tactics }
            clubs[idx].manager = manager.fullName
            clubs[idx].ensureTacticalIntegrity()
            if newSeason { seasonLedger = FinanceLedger(startingBalance: clubs[idx].finances.balance) }
        }
        if newSeason {
            pendingTransferOffers = []
            clinchedHonours = []
        }
        reportFriendNews(knownMoves: knownMoves, knownResults: knownResults)
    }

    /// Saves and disconnects the shared world. What is left in memory is no
    /// longer a career, so nothing can write it over the real one.
    func closeSharedWorld() {
        guard sharedWorldId != nil else { return }
        try? SaveManager.shared.autoSaveNow(gameState: self)
        let world = worldCoordinator
        Task { @MainActor in world?.stop() }
        worldCoordinator = nil
        sharedWorldId = nil
        sharedWorldOpponentClubId = nil
        sharedWorldTurn = 0
        sharedWorldHoldsTurn = false
        hasStartedCareer = false
        liveMatch = nil
    }

    /// Leaves the shared world and loads the player's own career back in.
    @MainActor
    func returnToOwnCareer() async {
        guard sharedWorldId != nil else { return }
        closeSharedWorld()
        workingLabel = "Loading your career…"
        let career = await Task.detached(priority: .userInitiated) { TouchlineApp.loadWorld() }.value
        let screen = currentScreen
        replaceContents(with: career)
        currentScreen = screen
        workingLabel = nil
    }
}
