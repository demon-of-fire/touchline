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
                                subtitle: "Two managers, one world. Each picks a different club and plays through the season together.")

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
                    default:
                        EmptyView()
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
                    MenuRowLabel(icon: "chevron.left", title: "Back", detail: nil)
                }
                .buttonStyle(.gfOutline)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 32)
        }
        .stadiumBackground()
    }

    private var hasExistingWorld: Bool {
        gameState.sharedWorldId != nil
    }

    // MARK: - Lobby

    private var lobbySection: some View {
        VStack(spacing: 14) {
            SetupTextField(title: "Your Name", text: $room.playerName)

            if hasExistingWorld {
                resumeSection
            }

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
                             title: hasExistingWorld ? "New World" : "Host World",
                             detail: "Create a room using your current save")
            }
            .buttonStyle(hasExistingWorld ? .gfOutline : .gfPrimary)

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
                            if hasExistingWorld {
                                await c.resumeFromSave()
                            }
                        } catch {
                            errorMessage = "Could not join room."
                        }
                    }
                } label: {
                    Text(hasExistingWorld ? "Rejoin" : "Join")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.gfPrimary)
                .disabled(roomCodeInput.count < 4)
            }
        }
    }

    // MARK: - Resume existing world

    private var resumeSection: some View {
        VStack(spacing: 10) {
            if let opClub = gameState.sharedWorldOpponentClubId,
               let club = gameState.clubs.first(where: { $0.id == opClub }) {
                HStack(spacing: 8) {
                    CrestView(club: club, size: 24)
                    Text("vs \(club.name)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(gameState.season.currentDate)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
            }

            Button {
                Task {
                    do {
                        try await room.createRoom()
                        let c = WorldCoordinator(room: room, gameState: gameState)
                        coordinator = c
                        gameState.worldCoordinator = c
                        c.start()
                        await c.resumeFromSave()
                    } catch {
                        errorMessage = "Could not create room."
                    }
                }
            } label: {
                MenuRowLabel(icon: "arrow.clockwise.circle.fill",
                             title: "Resume World",
                             detail: "Continue your shared world from where you left off")
            }
            .buttonStyle(.gfPrimary)

            Text("Both players must join the same room to resume")
                .font(.caption2)
                .foregroundStyle(.secondary)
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
}
