import SwiftUI

public struct SharedWorldView: View {
    @Environment(GameState.self) private var gameState
    @State private var room = RoomManager()
    @State private var coordinator: WorldCoordinator?
    @State private var roomCodeInput = ""
    @State private var errorMessage: String?

    private var phase: WorldCoordinator.Phase {
        coordinator?.phase ?? .lobby
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                SetupStepHeader(title: "Shared World",
                                subtitle: "Two managers, one world. Pick different clubs and take turns advancing the season.")

                if coordinator == nil {
                    lobbySection
                } else {
                    switch phase {
                    case .lobby:
                        waitingSection
                    case .pickingClubs:
                        clubPickSection
                    case .syncing:
                        syncingSection
                    case .myTurn:
                        myTurnSection
                    case .waitingForOpponent:
                        waitingTurnSection
                    case .matchDay:
                        matchDaySection
                    case .seasonOver:
                        seasonOverSection
                    }
                }

                if let err = errorMessage ?? coordinator?.errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                Button {
                    room.disconnect()
                    coordinator = nil
                    gameState.worldCoordinator = nil
                    gameState.currentScreen = .multiplayer
                } label: {
                    MenuRowLabel(icon: "chevron.left", title: "Leave", detail: nil)
                }
                .buttonStyle(.gfOutline)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 32)
        }
        .stadiumBackground()
    }

    // MARK: - Lobby (not connected yet)

    private var lobbySection: some View {
        VStack(spacing: 14) {
            SetupTextField(title: "Your Name", text: $room.playerName)

            Button {
                Task {
                    do {
                        try await room.createRoom()
                        let c = WorldCoordinator(room: room, gameState: gameState)
                        coordinator = c
                        gameState.worldCoordinator = c
                        c.start()
                    } catch {
                        errorMessage = "Could not create room."
                    }
                }
            } label: {
                MenuRowLabel(icon: "plus.circle.fill",
                             title: "Host World",
                             detail: "Create a room using your current save")
            }
            .buttonStyle(.gfPrimary)

            HStack(spacing: 10) {
                TextField("Room Code", text: $roomCodeInput)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 160)

                Button {
                    Task {
                        do {
                            try await room.joinRoom(code: roomCodeInput)
                            let c = WorldCoordinator(room: room, gameState: gameState)
                            coordinator = c
                            gameState.worldCoordinator = c
                            c.start()
                        } catch {
                            errorMessage = "Could not join room."
                        }
                    }
                } label: {
                    Text("Join")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.gfPrimary)
                .disabled(roomCodeInput.count < 4)
            }
        }
    }

    // MARK: - Waiting for opponent

    private var waitingSection: some View {
        VStack(spacing: 14) {
            if let code = room.roomCode {
                VStack(spacing: 6) {
                    Text("ROOM CODE")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color(hex: "FFC857"))
                    Text(code)
                        .font(.system(size: 48, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white)
                    Text("Share this code with your friend")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if room.opponentName != nil {
                Text("\(room.opponentName!) joined")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.green)

                if room.role == .host {
                    Button {
                        Task { await coordinator?.uploadWorld() }
                    } label: {
                        MenuRowLabel(icon: "arrow.up.circle.fill",
                                     title: "Start Shared World",
                                     detail: "Upload your save and pick clubs")
                    }
                    .buttonStyle(.gfPrimary)
                }
            } else {
                ProgressView()
                    .tint(.white)
                Text("Waiting for a friend to join...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Club picking

    private var clubPickSection: some View {
        VStack(spacing: 14) {
            Text("Pick a club to manage")
                .font(.system(size: 16, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)

            if let opName = coordinator?.opponentClubName {
                HStack(spacing: 6) {
                    Image(systemName: "person.fill")
                        .foregroundStyle(Color(hex: "FFC857"))
                    Text("\(room.opponentName ?? "Opponent") chose \(opName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(gameState.clubs.sorted(by: { $0.reputation > $1.reputation }).prefix(30), id: \.id) { club in
                let isOpponent = club.id == coordinator?.opponentClubId
                let isMine = club.id == gameState.userClubId
                Button {
                    coordinator?.selectClub(club.id)
                } label: {
                    HStack {
                        CrestView(club: club, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(club.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(isMine ? Color(hex: "FFC857") : .white)
                            Text(club.leagueTier.displayName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if isMine {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color(hex: "FFC857"))
                        }
                        if isOpponent {
                            Text("Taken")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.red)
                        }
                    }
                }
                .disabled(isOpponent)
                .opacity(isOpponent ? 0.5 : 1)
            }
        }
    }

    // MARK: - Syncing

    private var syncingSection: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(.white)
            Text(coordinator?.statusMessage ?? "Syncing...")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - My Turn

    private var myTurnSection: some View {
        VStack(spacing: 14) {
            turnHeader

            if let fixture = gameState.nextUserFixture {
                VStack(spacing: 4) {
                    Text("Next match: \(fixture.date)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let opponent = gameState.club(withId: fixture.opponentId(for: gameState.userClubId!) ?? UUID()) {
                        Text("vs \(opponent.name)")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }

            Button {
                coordinator?.advanceOneDay()
            } label: {
                MenuRowLabel(icon: "forward.fill",
                             title: "Advance Day",
                             detail: "Simulate one day and pass turn")
            }
            .buttonStyle(.gfPrimary)

            dashboardLink
        }
    }

    // MARK: - Waiting for opponent's turn

    private var waitingTurnSection: some View {
        VStack(spacing: 14) {
            turnHeader

            ProgressView()
                .tint(.white)
            Text(coordinator?.statusMessage ?? "Waiting...")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)

            dashboardLink
        }
    }

    // MARK: - Match Day

    private var matchDaySection: some View {
        VStack(spacing: 14) {
            turnHeader

            Text("Match Day!")
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .foregroundStyle(Color(hex: "FFC857"))

            Button {
                if gameState.selectTodaysUserFixture() {
                    gameState.currentScreen = .matchDay
                }
            } label: {
                MenuRowLabel(icon: "sportscourt.fill",
                             title: "Play Match",
                             detail: "Play your fixture live")
            }
            .buttonStyle(.gfPrimary)

            Button {
                simulateMyMatch()
            } label: {
                MenuRowLabel(icon: "forward.frame.fill",
                             title: "Simulate Match",
                             detail: "Get an instant result")
            }
            .buttonStyle(.gfOutline)
        }
    }

    private func simulateMyMatch() {
        guard let fixtureId = gameState.activeMatchFixtureId ?? gameState.todaysUserFixture?.id else { return }
        gameState.applyTeamTalkIfNeeded()
        if gameState.simulateFixture(id: fixtureId) {
            coordinator?.finishedMatch()
            gameState.currentScreen = .postMatch
        }
    }

    // MARK: - Season Over

    private var seasonOverSection: some View {
        VStack(spacing: 14) {
            Text("Season Complete")
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .foregroundStyle(Color(hex: "FFC857"))

            Text("The season is over. Check the standings!")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Shared components

    private var turnHeader: some View {
        VStack(spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(gameState.userClub?.name ?? "Your Club")
                        .font(.system(size: 16, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                    Text("vs \(coordinator?.opponentClubName ?? "Opponent")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(coordinator?.currentDate ?? "")
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: "FFC857"))
            }
            .padding(.horizontal, 4)
        }
    }

    private var dashboardLink: some View {
        Button {
            gameState.currentScreen = .dashboard
        } label: {
            MenuRowLabel(icon: "house.fill",
                         title: "Dashboard",
                         detail: "Manage tactics, transfers, squad")
        }
        .buttonStyle(.gfOutline)
    }
}
