import SwiftUI

public struct RoomView: View {
    @Environment(GameState.self) private var gameState
    @State private var room = RoomManager()
    @State private var joinCode = ""
    @State private var showJoinField = false
    @State private var errorMessage: String?
    @State private var coordinator: MatchCoordinator?

    public var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                SetupStepHeader(step: 1, total: 3,
                                title: "Room",
                                subtitle: "Create a room and share the code, or join with a code from your friend.")

                connectionStatus

                if room.state == .disconnected {
                    VStack(spacing: 14) {
                        // Player name.
                        SetupTextField(title: "Your Name", text: $room.playerName)

                        Button {
                            Task { await createRoom() }
                        } label: {
                            MenuRowLabel(icon: "plus.circle.fill",
                                         title: "Create Room",
                                         detail: "Host a game and get a code to share")
                        }
                        .buttonStyle(.gfPrimary)
                        .accessibilityLabel("Create room. Host a game and get a code to share")

                        Button { showJoinField = true } label: {
                            MenuRowLabel(icon: "person.badge.plus",
                                         title: "Join Room",
                                         detail: "Enter a 6-digit code from your friend")
                        }
                        .buttonStyle(.gfOutline)
                        .accessibilityLabel("Join room. Enter a 6 digit code from your friend")

                        if showJoinField {
                            HStack(spacing: 12) {
                                TextField("Room Code", text: $joinCode)
                                    .keyboardType(.numberPad)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: 160)
                                    .accessibilityLabel("Room code, 6 digits")
                                Button("Join") {
                                    Task { await joinRoom() }
                                }
                                .buttonStyle(.gfPrimary)
                                .disabled(joinCode.count != 6)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }

                if room.state == .connected {
                    connectedSection
                }

                if let err = errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                Button { disconnect() } label: {
                    MenuRowLabel(icon: "chevron.left", title: "Back", detail: nil)
                }
                .buttonStyle(.gfOutline)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 32)
        }
        .stadiumBackground()
        .navigationTitle("Room")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var connectionStatus: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 10, height: 10)
            Text(statusText)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
            Spacer()
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Connection status: \(statusText)")
    }

    private var statusColor: Color {
        switch room.state {
        case .disconnected: return .gray
        case .connecting: return .yellow
        case .connected: return .green
        case .error: return .red
        }
    }

    private var statusText: String {
        switch room.state {
        case .disconnected: return "Not connected"
        case .connecting: return "Connecting..."
        case .connected:
            if let opp = room.opponentName { return "Connected — \(opp) is here" }
            return "Connected — waiting for opponent"
        case .error(let msg): return "Error: \(msg)"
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
                        .font(.system(size: 48, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .kerning(6)
                        .foregroundStyle(.white)
                        .accessibilityLabel("Room code: \(code.map { String($0) }.joined(separator: " "))")
                    Text("Share this code with your friend")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
            }

            if room.opponentName != nil {
                Button {
                    let coord = MatchCoordinator(room: room, role: room.role ?? .host)
                    coordinator = coord
                    gameState.multiplayerCoordinator = coord
                    gameState.currentScreen = .multiplayerMatch
                } label: {
                    MenuRowLabel(icon: "sportscourt.fill",
                                 title: "Pick Clubs",
                                 detail: "Choose your club and start the match")
                }
                .buttonStyle(.gfPrimary)
                .accessibilityLabel("Pick clubs and start the match")
            }
        }
    }

    private func createRoom() async {
        errorMessage = nil
        do {
            try await room.createRoom()
        } catch {
            errorMessage = "Could not create room. Check the server is running."
        }
    }

    private func joinRoom() async {
        errorMessage = nil
        do {
            try await room.joinRoom(code: joinCode)
        } catch {
            errorMessage = "Could not join room. Check the code and server."
        }
    }

    private func disconnect() {
        room.disconnect()
        gameState.multiplayerCoordinator = nil
        gameState.currentScreen = .multiplayer
    }
}
