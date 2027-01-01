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

    /// Saves the career in memory, then puts the shared world in its place.
    @MainActor
    func openSharedWorld(id: String, world: GameState) {
        if sharedWorldId == nil { try? SaveManager.shared.autoSaveNow(gameState: self) }
        let screen = currentScreen
        liveMatch = nil
        replaceContents(with: world)
        repairUserClubMark()
        currentScreen = screen
        sharedWorldId = id
        sharedWorldOpponentClubId = world.sharedWorldOpponentClubId
        sharedWorldTurn = world.sharedWorldTurn
        sharedWorldHoldsTurn = world.sharedWorldHoldsTurn
    }

    /// Takes in the other device's world. This player's own club and
    /// everything personal (inbox, bids, scouting, manager) stay as they are
    /// here. `agreed` is the world both had before, to keep dealings made since.
    func adoptSharedWorld(_ world: GameState, agreed: GameState? = nil) {
        guard let uid = userClubId, let mine = userClub, let theirCopy = world.club(withId: uid) else { return }
        let knownMoves = Set(transferHistory.map(\.id))
        let knownResults = Set(season.fixtures.filter(\.isPlayed).map(\.id))

        // Players this club let go that the other device still has here.
        let squad = Set(mine.players.map(\.id))
        let before = Set((agreed?.club(withId: uid)?.players ?? []).map(\.id)).union(theirCopy.players.map(\.id))
        let left = before.subtracting(squad)
        var sold: [(Player, UUID)] = []
        var released: [Player] = []
        if !left.isEmpty {
            for club in clubs where club.id != uid {
                sold += club.players.filter { left.contains($0.id) }.map { ($0, club.id) }
            }
            released = freeAgents.filter { left.contains($0.id) }
        }
        let ownRecords = transferHistory.filter { $0.fromClubId == uid || $0.toClubId == uid }
        let ownInstallments = transferInstallments.filter { $0.payerClubId == uid || $0.payeeClubId == uid }

        clubs = world.clubs
        leagues = world.leagues
        season = world.season
        freeAgents = world.freeAgents
        transferHistory = world.transferHistory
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
        // The rest of football is the same story on both devices.
        news = (news.filter(\.isInboxMessage) + world.news.filter { !$0.isInboxMessage })
            .enumerated().sorted { ($1.element.date, $0.offset) < ($0.element.date, $1.offset) }.map(\.element)

        for idx in clubs.indices {
            clubs[idx].isUserClub = clubs[idx].id == uid
            guard clubs[idx].isUserClub else { continue }
            let division = clubs[idx].leagueTier
            clubs[idx] = mine
            clubs[idx].isUserClub = true
            clubs[idx].leagueTier = division
        }
        dropDuplicates(of: uid)
        for (player, to) in sold where self.player(withId: player.id) == nil {
            guard let i = clubs.firstIndex(where: { $0.id == to }) else { continue }
            clubs[i].players.append(player)
            clubs[i].ensureTacticalIntegrity()
        }
        let free = Set(freeAgents.map(\.id))
        freeAgents += released.filter { !free.contains($0.id) && self.player(withId: $0.id) == nil }

        let records = Set(transferHistory.map(\.id))
        transferHistory += ownRecords.filter { !records.contains($0.id) }
        transferInstallments = world.transferInstallments.filter { $0.payerClubId != uid && $0.payeeClubId != uid } + ownInstallments
        activeMatchFixtureId = todaysUserFixture?.id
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
        linkedMatch = nil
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

    // MARK: - 1v1

    /// Saves the career in memory, then sets up a one-off match against the
    /// friend's club. Nothing of it is ever saved.
    @MainActor
    func openDuel(_ world: GameState, friend: UUID) {
        if duelFriendId == nil, sharedWorldId == nil { try? SaveManager.shared.autoSaveNow(gameState: self) }
        savesDisabled = true
        liveMatch = nil
        replaceContents(with: world)
        duelFriendId = friend
        selectTodaysUserFixture()
        currentScreen = .matchDay
    }

    /// Puts the player's own career back after a 1v1.
    @MainActor
    func closeDuel() async {
        linkedMatch = nil
        multiplayerCoordinator = nil
        guard duelFriendId != nil else { return }
        duelFriendId = nil
        liveMatch = nil
        hasStartedCareer = false
        workingLabel = "Loading your career…"
        let career = await Task.detached(priority: .userInitiated) { TouchlineApp.loadWorld() }.value
        let screen = currentScreen
        replaceContents(with: career)
        currentScreen = screen
        savesDisabled = false
        workingLabel = nil
    }
}
