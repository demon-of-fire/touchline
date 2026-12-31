import SwiftUI

public struct SharedWorldView: View {
    @Environment(GameState.self) private var gameState
    @State private var room = RoomManager()
    @State private var worldSync: WorldSync?
    @State private var worldId: String = ""
    @State private var opponentClubId: UUID?
    @State private var phase: Phase = .setup
    @State private var errorMessage: String?
    @State private var isSyncing = false

    enum Phase {
        case setup
        case connected
        case pickClubs
        case playing
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                SetupStepHeader(title: "Shared World",
                                subtitle: "Two managers, one world. Each picks a different club and takes turns advancing the calendar.")

                switch phase {
                case .setup:
                    setupSection
                case .connected:
                    connectedSection
                case .pickClubs:
                    clubPickSection
                case .playing:
                    playingSection
                }

                if let err = errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                Button {
                    room.disconnect()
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
        .navigationTitle("Shared World")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var setupSection: some View {
        VStack(spacing: 14) {
            SetupTextField(title: "Your Name", text: $room.playerName)

            Button {
                Task {
                    do {
                        try await room.createRoom()
                        worldSync = WorldSync(room: room)
                        phase = .connected
                    } catch {
                        errorMessage = "Could not create room."
                    }
                }
            } label: {
                MenuRowLabel(icon: "plus.circle.fill",
                             title: "Host World",
                             detail: "Create a room and upload your save")
            }
            .buttonStyle(.gfPrimary)

            Button {
                Task {
                    do {
                        try await room.joinRoom(code: worldId)
                        worldSync = WorldSync(room: room)
                        phase = .connected
                    } catch {
                        errorMessage = "Could not join room."
                    }
                }
            } label: {
                MenuRowLabel(icon: "person.badge.plus",
                             title: "Join World",
                             detail: "Enter a room code to join")
            }
            .buttonStyle(.gfOutline)

            TextField("Room Code", text: $worldId)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
        }
    }

    private var connectedSection: some View {
        VStack(spacing: 14) {
            if let code = room.roomCode {
                VStack(spacing: 6) {
                    Text("ROOM CODE")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color(hex: "FFC857"))
                    Text(code)
                        .font(.system(size: 48, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white)
                }
            }

            if room.opponentName != nil {
                Button {
                    phase = .pickClubs
                } label: {
                    MenuRowLabel(icon: "sportscourt.fill",
                                 title: "Pick Clubs",
                                 detail: "Choose which club each of you manages")
                }
                .buttonStyle(.gfPrimary)
            } else {
                Text("Waiting for your friend to join...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var clubPickSection: some View {
        VStack(spacing: 14) {
            Text("Pick a club that is not your opponent's.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(gameState.clubs.sorted(by: { $0.reputation > $1.reputation }).prefix(20)) { club in
                let isOpponent = club.id == opponentClubId
                let isMine = club.id == gameState.userClubId
                Button {
                    gameState.userClubId = club.id
                    worldSync?.sendClubSelected(clubId: club.id)
                } label: {
                    HStack {
                        CrestView(club: club, size: 32)
                        Text(club.name)
                            .foregroundStyle(isMine ? Color(hex: "FFC857") : .white)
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

            if gameState.userClubId != nil {
                Button {
                    phase = .playing
                } label: {
                    Text("Start Season")
                        .font(.system(size: 16, weight: .heavy, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.gfPrimary)
            }
        }
    }

    private var playingSection: some View {
        VStack(spacing: 14) {
            Text("Shared World in progress.")
                .font(.system(size: 18, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)

            Text("Advance the calendar from your Dashboard. Your opponent's results will sync automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                gameState.currentScreen = .dashboard
            } label: {
                MenuRowLabel(icon: "house.fill",
                             title: "Go to Dashboard",
                             detail: "Manage your club and advance the season")
            }
            .buttonStyle(.gfPrimary)
        }
    }
}
