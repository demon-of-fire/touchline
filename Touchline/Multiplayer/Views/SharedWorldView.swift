import SwiftUI

public struct SharedWorldView: View {
    @Environment(GameState.self) private var gameState
    @State private var room = RoomManager()
    @State private var coordinator: WorldCoordinator?
    @State private var worlds: [SharedWorldInfo] = []
    @State private var errorMessage: String?
    @State private var showingNewWorld = false
    @State private var showingJoinWorld = false
    @State private var joinCode = ""
    @State private var selectedDatapack: String = "Default"

    private var phase: WorldCoordinator.Phase {
        coordinator?.phase ?? .lobby
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                SetupStepHeader(title: "Shared World",
                                subtitle: "Two managers, one world.")

                if coordinator != nil {
                    activeSection
                } else {
                    worldListSection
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
        .onAppear { worlds = SharedWorldStore.shared.loadAll() }
    }

    // MARK: - World List

    private var worldListSection: some View {
        VStack(spacing: 14) {
            if worlds.isEmpty && !showingNewWorld {
                Text("No shared worlds yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }

            ForEach(worlds) { world in
                worldRow(world)
            }

            if showingNewWorld {
                newWorldSetup
            } else if showingJoinWorld {
                joinWorldSetup
            } else {
                Button {
                    showingNewWorld = true
                } label: {
                    MenuRowLabel(icon: "plus.circle.fill",
                                 title: "New World",
                                 detail: "Create and host a shared career")
                }
                .buttonStyle(.gfPrimary)

                Button {
                    showingJoinWorld = true
                } label: {
                    MenuRowLabel(icon: "person.badge.plus",
                                 title: "Join World",
                                 detail: "Enter a code from your friend")
                }
                .buttonStyle(.gfOutline)
            }
        }
    }

    private func worldRow(_ world: SharedWorldInfo) -> some View {
        Button {
            resumeWorld(world)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(world.myClubName)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color(hex: "FFC857"))
                        Text("vs")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(world.opponentClubName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    HStack(spacing: 8) {
                        Text(world.lastDate)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        Text("with \(world.opponentPlayerName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color(hex: "FFC857"))
            }
            .padding(12)
            .background(Color.gfNavy.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                SharedWorldStore.shared.delete(id: world.id)
                worlds = SharedWorldStore.shared.loadAll()
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    // MARK: - Resume

    private func resumeWorld(_ world: SharedWorldInfo) {
        Task {
            do {
                let r = RoomManager()
                r.playerName = room.playerName.isEmpty ? "Player" : room.playerName
                room = r
                try await r.connectToWorld(id: world.id)
                let c = WorldCoordinator(room: r, gameState: gameState)
                coordinator = c
                gameState.worldCoordinator = c
                gameState.sharedWorldId = world.id
                gameState.sharedWorldOpponentClubId = world.opponentClubId
                gameState.userClubId = world.myClubId
                c.start()
                await c.resumeFromSave()
            } catch {
                errorMessage = "Could not connect."
            }
        }
    }

    // MARK: - Active Session (waiting/picking/syncing)

    private var activeSection: some View {
        VStack(spacing: 14) {
            switch phase {
            case .lobby, .waitingForOpponent:
                waitingSection
            case .pickingClubs:
                clubPickSection
            case .syncing:
                syncingSection
            default:
                EmptyView()
            }
        }
    }

    // MARK: - Waiting for opponent

    private var waitingSection: some View {
        VStack(spacing: 14) {
            if let code = room.roomCode {
                VStack(spacing: 4) {
                    Text("ROOM CODE")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color(hex: "FFC857"))
                    Text(code)
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .kerning(4)
                        .foregroundStyle(.white)
                    Text("Share this with your friend")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if room.opponentName != nil {
                Text("\(room.opponentName!) joined")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.green)

                if room.role == .host && phase == .lobby {
                    Button {
                        Task { await coordinator?.uploadWorld() }
                    } label: {
                        MenuRowLabel(icon: "arrow.up.circle.fill",
                                     title: "Start",
                                     detail: "Begin and pick clubs")
                    }
                    .buttonStyle(.gfPrimary)
                }
            } else {
                ProgressView()
                    .tint(.white)
                Text("Waiting for opponent to join...")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("They open the same world on their device")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - New World Setup

    private var newWorldSetup: some View {
        VStack(spacing: 14) {
            SetupTextField(title: "Your Name", text: $room.playerName)

            let packs = DatapackStore.shared.list()
            VStack(alignment: .leading, spacing: 6) {
                Text("DATAPACK")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(hex: "FFC857"))

                Menu {
                    Button {
                        selectedDatapack = "Default"
                    } label: {
                        if selectedDatapack == "Default" {
                            Label("Default", systemImage: "checkmark")
                        } else {
                            Text("Default")
                        }
                    }
                    ForEach(packs, id: \.self) { name in
                        Button {
                            selectedDatapack = name
                        } label: {
                            if selectedDatapack == name {
                                Label(name, systemImage: "checkmark")
                            } else {
                                Text(name)
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(selectedDatapack)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(Color.gfNavy.opacity(0.5))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            Button {
                Task {
                    do {
                        if selectedDatapack != "Default" {
                            DatapackStore.shared.activeName = selectedDatapack
                        } else {
                            DatapackStore.shared.activeName = nil
                        }
                        let fresh = GameState.makeFreshWorld()
                        gameState.replaceContents(with: fresh)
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
                MenuRowLabel(icon: "globe",
                             title: "Create World",
                             detail: "Share room code with your friend")
            }
            .buttonStyle(.gfPrimary)

            Button {
                showingNewWorld = false
            } label: {
                Text("Cancel")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Join World

    private var joinWorldSetup: some View {
        VStack(spacing: 14) {
            SetupTextField(title: "Your Name", text: $room.playerName)

            VStack(alignment: .leading, spacing: 6) {
                Text("ROOM CODE")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(hex: "FFC857"))
                TextField("6-digit code", text: $joinCode)
                    .keyboardType(.numberPad)
                    .font(.system(size: 24, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(Color.gfNavy.opacity(0.5))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            Button {
                Task {
                    do {
                        try await room.joinRoom(code: joinCode)
                        let c = WorldCoordinator(room: room, gameState: gameState)
                        coordinator = c
                        gameState.worldCoordinator = c
                        c.start()
                    } catch {
                        errorMessage = "Could not join. Check the code."
                    }
                }
            } label: {
                MenuRowLabel(icon: "globe",
                             title: "Join",
                             detail: "Connect to your friend's world")
            }
            .buttonStyle(.gfPrimary)
            .disabled(joinCode.count != 6)

            Button {
                showingJoinWorld = false
            } label: {
                Text("Cancel")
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

            if coordinator?.opponentClubId != nil {
                HStack(spacing: 6) {
                    Image(systemName: "person.fill")
                        .foregroundStyle(Color(hex: "FFC857"))
                    Text("\(room.opponentName ?? "Opponent") has picked")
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
