import SwiftUI

public struct MultiplayerMenuView: View {
    @Environment(GameState.self) private var gameState
    @State private var mode: MultiplayerMode?

    enum MultiplayerMode {
        case oneVsOne
        case sharedWorld
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                SetupStepHeader(title: "Multiplayer",
                                subtitle: "Play with a friend over the internet. You need to be on the same network or have a server running.")

                VStack(spacing: 14) {
                    Button {
                        mode = .oneVsOne
                        gameState.currentScreen = .multiplayerLobby
                    } label: {
                        MenuRowLabel(icon: "person.2.fill",
                                     title: "1v1 Match",
                                     detail: "Pick a club each and play a match against each other")
                    }
                    .buttonStyle(.gfPrimary)
                    .accessibilityLabel("1v1 Match. Pick a club each and play a match against each other")

                    Button {
                        mode = .sharedWorld
                        gameState.currentScreen = .multiplayerLobby
                    } label: {
                        MenuRowLabel(icon: "globe",
                                     title: "Shared World",
                                     detail: "Share a career with a friend. Each manages a different club")
                    }
                    .buttonStyle(.gfOutline)
                    .accessibilityLabel("Shared World. Share a career with a friend, each managing a different club")

                    Button { gameState.currentScreen = .mainMenu } label: {
                        MenuRowLabel(icon: "chevron.left", title: "Back", detail: nil)
                    }
                    .buttonStyle(.gfOutline)
                }
                .padding(.horizontal, 4)

                serverInfo
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 32)
        }
        .stadiumBackground()
        .navigationTitle("Multiplayer")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var serverInfo: some View {
        VStack(spacing: 6) {
            Text("Server: \(ServerConfig.baseURL)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text("Both players must be able to reach the server.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal)
    }
}
