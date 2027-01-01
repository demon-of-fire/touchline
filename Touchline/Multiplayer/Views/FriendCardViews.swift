import SwiftUI

/// The friend on Home: their club, where they stand, and what they are doing.
/// During their match it is the live score.
struct FriendCard: View {
    @Environment(GameState.self) private var gameState
    let world: WorldCoordinator
    @State private var open = false

    private var standing: String? {
        guard let friend = gameState.sharedOpponentId, let club = gameState.club(withId: friend),
              let league = gameState.leagues.first(where: { $0.clubIds.contains(friend) }) else { return nil }
        let table = gameState.standings(for: league)
        guard let i = table.firstIndex(where: { $0.clubId == friend }) else { return nil }
        var text = "\(club.leagueTier.shortLabel) · \(i + 1)\(DashboardView.ordinal(i + 1)) · \(table[i].points) pts"
        if let mine = table.first(where: { $0.clubId == gameState.userClubId }) {
            let gap = mine.points - table[i].points
            text += gap == 0 ? " · level with you" : gap > 0 ? " · \(gap) behind you" : " · \(-gap) ahead of you"
        }
        return text
    }

    var body: some View {
        if let friend = gameState.sharedOpponentId, let club = gameState.club(withId: friend) {
            Button { open = true } label: {
                HStack(spacing: 12) {
                    CrestView(club: club, size: 34)
                        .overlay(alignment: .bottomTrailing) {
                            Circle().fill(world.isConnected ? Color.green : Color.gray)
                                .frame(width: 11, height: 11)
                                .overlay(Circle().stroke(Color.gfNavy, lineWidth: 2))
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(world.friendName) · \(club.name)")
                            .font(.subheadline.weight(.bold)).lineLimit(1).minimumScaleFactor(0.8)
                        if let live = world.friendStatus?.live, world.isConnected {
                            Text("\(gameState.clubName(for: live.homeId)) \(live.homeGoals)-\(live.awayGoals) \(gameState.clubName(for: live.awayId)) · \(live.isOver ? "FT" : "\(live.minute)'")")
                                .font(.caption.weight(.heavy).monospacedDigit())
                                .foregroundStyle(Color(hex: "FFC857"))
                                .lineLimit(1).minimumScaleFactor(0.7)
                        } else {
                            Text(world.isConnected ? world.friendStatus?.doing ?? "Online" : "Offline")
                                .font(.caption).foregroundStyle(Color(hex: "FFC857"))
                        }
                        if let standing {
                            Text(standing).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .overlay(alignment: .topTrailing) {
                            if world.unreadMessages > 0 {
                                Text("\(world.unreadMessages)").font(.caption2.weight(.heavy)).padding(4)
                                    .background(Circle().fill(Color(hex: "E4573D"))).offset(x: 10, y: -10)
                            }
                        }
                }
                .foregroundStyle(.white)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.gfSurface))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens their match and your messages")
            .sheet(isPresented: $open) { FriendView(world: world).environment(gameState) }
        }
    }
}

/// The friend's match as it happens, and messages between the two.
struct FriendView: View {
    @Environment(GameState.self) private var gameState
    @Environment(\.dismiss) private var dismiss
    let world: WorldCoordinator
    @State private var text = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let live = world.friendStatus?.live, world.isConnected { match(live) }
                        ForEach(world.messages) { message in
                            Text(message.text)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 14).fill(message.isMine ? Color(hex: "1B4D52") : Color.gfNavy))
                                .frame(maxWidth: .infinity, alignment: message.isMine ? .trailing : .leading)
                                .accessibilityLabel("\(message.isMine ? "You" : world.friendName): \(message.text)")
                        }
                        if world.messages.isEmpty, world.friendStatus?.live == nil {
                            Text("Messages and their live matches show here.")
                                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        }
                    }
                    .padding()
                }
                .defaultScrollAnchor(.bottom)
                HStack {
                    TextField("Message \(world.friendName)", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit(send)
                    Button("Send", action: send)
                        .buttonStyle(.borderedProminent)
                        .disabled(!world.isConnected || text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding([.horizontal, .bottom])
            }
            .foregroundStyle(.white)
            .stadiumBackground()
            .navigationTitle(world.friendName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { world.isReadingMessages = true }
        .onDisappear { world.isReadingMessages = false }
    }

    private func send() {
        world.sendMessage(text)
        text = ""
    }

    private func match(_ live: FriendStatus.Live) -> some View {
        VStack(spacing: 8) {
            Text("\(live.competition) · \(live.isOver ? "Full time" : "\(live.minute)'")")
                .font(.caption.weight(.bold)).foregroundStyle(.secondary)
            Text("\(gameState.clubName(for: live.homeId)) \(live.homeGoals)-\(live.awayGoals) \(gameState.clubName(for: live.awayId))")
                .font(.gfDisplay(22)).multilineTextAlignment(.center)
            ForEach(live.lines.reversed()) { line in
                HStack(alignment: .top) {
                    Text("\(line.minute)'").font(.caption.weight(.heavy).monospacedDigit()).frame(width: 32, alignment: .leading)
                    Text(line.text).font(line.isGoal ? .subheadline.weight(.heavy) : .subheadline)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(line.isGoal ? Color(hex: "FFC857") : .white)
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.gfSurface))
    }
}
