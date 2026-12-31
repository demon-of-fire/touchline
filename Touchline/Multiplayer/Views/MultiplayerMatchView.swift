import SwiftUI

public struct MultiplayerMatchView: View {
    @Environment(GameState.self) private var gameState
    @State private var pane: Pane = .commentary
    @State private var editingTactics = false
    @State private var goalFlash: MatchEvent?
    @State private var previousEventCount = 0
    @State private var showLeaveConfirm = false

    enum Pane: String, CaseIterable { case commentary = "Commentary", stats = "Stats", lineups = "Lineups" }

    private var coordinator: MatchCoordinator? { gameState.multiplayerCoordinator }

    public var body: some View {
        Group {
            if let coord = coordinator {
                switch coord.phase {
                case .pickingClubs:
                    ClubPickerView(coordinator: coord)
                case .waitingForOpponent, .countdown:
                    readyScreen(coord)
                case .playing, .paused, .finished:
                    matchBody(coord)
                }
            } else {
                ContentUnavailableView("No Multiplayer Session",
                                       systemImage: "person.2.slash")
            }
        }
        .navigationTitle(coordinator?.role == .host ? "Hosting" : "1v1 Match")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func readyScreen(_ coord: MatchCoordinator) -> some View {
        VStack(spacing: 20) {
            Spacer()

            Text("Both Ready")
                .font(.system(size: 28, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)

            HStack(spacing: 20) {
                VStack(spacing: 4) {
                    if let club = coord.myClub {
                        CrestView(club: club, size: 56)
                    }
                    Text(coord.myClub?.name ?? "???")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                }
                Text("vs")
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(hex: "FFC857"))
                VStack(spacing: 4) {
                    if let club = coord.opponentClub {
                        CrestView(club: club, size: 56)
                    }
                    Text(coord.opponentClubName ?? "???")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                }
            }

            if coord.role == .host {
                VStack(spacing: 10) {
                    Button {
                        coord.startMatch()
                    } label: {
                        Text("Kick Off")
                            .font(.system(size: 16, weight: .heavy, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.gfPrimary)

                    Button {
                        coord.simulateFullMatch()
                    } label: {
                        Text("Simulate")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.gfOutline)
                }
                .padding(.horizontal, 40)
            } else {
                Text("Waiting for host to start...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .stadiumBackground()
    }

    @ViewBuilder
    private func matchBody(_ coord: MatchCoordinator) -> some View {
        VStack(spacing: 14) {
            scoreboard(coord)

            GFTabs(selection: $pane, compact: true)
                .padding(.horizontal)

            Group {
                switch pane {
                case .commentary: commentaryList(coord)
                case .stats: statsView(coord)
                case .lineups: lineupsView(coord)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .overlay {
                if let goal = goalFlash {
                    goalBanner(goal)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }

            controls(coord)
        }
        .padding(.vertical)
        .stadiumBackground()
        .onChange(of: coord.matchEvents.count) { old, new in
            checkForGoalFlash(coord, old: old, new: new)
        }
        .alert("Leave Match?", isPresented: $showLeaveConfirm) {
            Button("Leave", role: .destructive) { leaveMatch() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The match will be abandoned.")
        }
        .sheet(isPresented: $editingTactics) {
            if let club = coord.myClub {
                MatchTacticsSheet(coordinator: coord, club: club)
            }
        }
    }

    // MARK: - Scoreboard

    private func scoreboard(_ coord: MatchCoordinator) -> some View {
        HStack(spacing: 0) {
            clubColumn(name: coord.myClub?.shortName ?? "???",
                        color: coord.myClub?.primaryColor ?? "#1F3A93",
                        isHome: coord.role == .host)
            VStack(spacing: 2) {
                Text("\(coord.latestSnapshot?.homeGoals ?? 0) - \(coord.latestSnapshot?.awayGoals ?? 0)")
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .accessibilityLabel("Score: \(coord.latestSnapshot?.homeGoals ?? 0) to \(coord.latestSnapshot?.awayGoals ?? 0)")
                Text(minuteLabel(coord))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(hex: "FFC857"))
            }
            .frame(minWidth: 80)
            clubColumn(name: coord.opponentClubShortName ?? "???",
                        color: coord.opponentClub?.primaryColor ?? "#FFFFFF",
                        isHome: coord.role != .host)
        }
        .padding(.horizontal)
    }

    private func clubColumn(name: String, color: String, isHome: Bool) -> some View {
        VStack(spacing: 4) {
            Circle()
                .fill(Color(hex: color))
                .frame(width: 36, height: 36)
            Text(name)
                .font(.system(size: 14, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
            Text(isHome ? "HOME" : "AWAY")
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func minuteLabel(_ coord: MatchCoordinator) -> String {
        switch coord.phase {
        case .finished: return "FT"
        case .paused(let reason): return "\(coord.currentMinute)' · \(reason)"
        default: return "\(coord.currentMinute)'"
        }
    }

    // MARK: - Commentary

    private func commentaryList(_ coord: MatchCoordinator) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(coord.matchEvents.reversed()) { event in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(event.minute)'")
                            .font(.system(size: 12, weight: .heavy, design: .monospaced))
                            .foregroundStyle(Color(hex: "FFC857"))
                            .frame(width: 30, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.shortText)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.white)
                            if !event.detailText.isEmpty && event.detailText != event.shortText {
                                Text(event.detailText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
            .padding(.vertical, 8)
        }
    }

    // MARK: - Stats

    private func statsView(_ coord: MatchCoordinator) -> some View {
        ScrollView {
            if let snap = coord.latestSnapshot {
                VStack(spacing: 12) {
                    statRow("Possession", home: "\(snap.homeStats.possession)%",
                            away: "\(snap.awayStats.possession)%")
                    statRow("Shots", home: "\(snap.homeStats.shots)",
                            away: "\(snap.awayStats.shots)")
                    statRow("On Target", home: "\(snap.homeStats.shotsOnTarget)",
                            away: "\(snap.awayStats.shotsOnTarget)")
                    statRow("Corners", home: "\(snap.homeStats.corners)",
                            away: "\(snap.awayStats.corners)")
                    statRow("Fouls", home: "\(snap.homeStats.fouls)",
                            away: "\(snap.awayStats.fouls)")
                    if snap.homeStats.xG > 0 || snap.awayStats.xG > 0 {
                        statRow("xG", home: String(format: "%.1f", snap.homeStats.xG),
                                away: String(format: "%.1f", snap.awayStats.xG))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
            } else {
                Text("No stats yet")
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
    }

    private func statRow(_ label: String, home: String, away: String) -> some View {
        HStack {
            Text(home)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 60, alignment: .trailing)
            Text(label)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
            Text(away)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 60, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(home) to \(away)")
    }

    // MARK: - Lineups

    private func lineupsView(_ coord: MatchCoordinator) -> some View {
        ScrollView {
            Text("Lineups are shown on the host's device.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding()
        }
    }

    // MARK: - Controls

    private func controls(_ coord: MatchCoordinator) -> some View {
        VStack(spacing: 10) {
            if coord.role == .host {
                hostControls(coord)
            } else {
                guestControls(coord)
            }
        }
        .padding(.horizontal, 18)
    }

    private func hostControls(_ coord: MatchCoordinator) -> some View {
        VStack(spacing: 10) {
            if case .waitingForOpponent = coord.phase {
                Button {
                    coord.startMatch()
                } label: {
                    Text("Kick Off")
                        .font(.system(size: 16, weight: .heavy, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.gfPrimary)

                Button {
                    coord.simulateFullMatch()
                } label: {
                    Text("Simulate")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.gfOutline)
            }

            HStack(spacing: 12) {
                if case .playing = coord.phase {
                    Button { coord.pauseMatch() } label: {
                        Image(systemName: "pause.fill")
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.gfOutline)
                    .accessibilityLabel("Pause match")
                } else if case .paused = coord.phase {
                    Button { coord.resumeMatch() } label: {
                        Image(systemName: "play.fill")
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.gfPrimary)
                    .accessibilityLabel("Resume match")
                }

                if case .paused = coord.phase {
                    Button { editingTactics = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.swap")
                            Text("Changes")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.gfOutline)
                    .accessibilityLabel("Make substitutions and tactical changes")
                }

                if case .paused = coord.phase {
                    Button {
                        coord.simulateFullMatch()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.frame.fill")
                            Text("Sim")
                        }
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.gfOutline)
                }

                Picker("Speed", selection: Binding(
                    get: { coord.matchSpeed },
                    set: { coord.matchSpeed = $0 }
                )) {
                    ForEach(MatchSettings.Speed.allCases) { speed in
                        Text(speed.rawValue).tag(speed)
                    }
                }
                .pickerStyle(.menu)
                .tint(.white)
                .accessibilityLabel("Match speed")
            }

            if case .finished = coord.phase {
                finishedControls()
            }

            Button { showLeaveConfirm = true } label: {
                Text("Leave")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func guestControls(_ coord: MatchCoordinator) -> some View {
        VStack(spacing: 10) {
            if case .paused = coord.phase {
                Button { editingTactics = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.swap")
                        Text("Changes")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.gfOutline)
                .accessibilityLabel("Make substitutions and tactical changes")
            }

            if case .playing = coord.phase {
                Text("Match in progress...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if case .finished = coord.phase {
                finishedControls()
            }

            Button { showLeaveConfirm = true } label: {
                Text("Leave")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func finishedControls() -> some View {
        VStack(spacing: 8) {
            Text("Full Time")
                .font(.system(size: 20, weight: .heavy, design: .rounded))
                .foregroundStyle(Color(hex: "FFC857"))
            Button { leaveMatch() } label: {
                Text("Back to Menu")
                    .font(.system(size: 16, weight: .heavy, design: .rounded))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.gfPrimary)
        }
    }

    // MARK: - Helpers

    private func checkForGoalFlash(_ coord: MatchCoordinator, old: Int, new: Int) {
        guard new > old else { return }
        let newEvents = coord.matchEvents.suffix(new - old)
        if let goal = newEvents.last(where: { $0.type == .goal || $0.type == .penalty }) {
            withAnimation(.spring(duration: 0.4)) { goalFlash = goal }
            Task {
                try? await Task.sleep(for: .seconds(3))
                withAnimation { goalFlash = nil }
            }
        }
    }

    private func goalBanner(_ event: MatchEvent) -> some View {
        VStack(spacing: 4) {
            Text("GOAL!")
                .font(.system(size: 36, weight: .black, design: .rounded))
                .foregroundStyle(Color(hex: "FFC857"))
            Text(event.shortText)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
            Text("\(event.minute)'")
                .font(.system(size: 14, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
        }
        .padding(24)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.gfNavy.opacity(0.95)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Goal! \(event.shortText), \(event.minute) minutes")
    }

    private func leaveMatch() {
        coordinator?.room.disconnect()
        gameState.multiplayerCoordinator = nil
        gameState.currentScreen = .mainMenu
    }
}

/// Edits the club in this match only: the editor works on a game state of
/// its own, never on the saved career.
private struct MatchTacticsSheet: View {
    let coordinator: MatchCoordinator
    @State private var editing: GameState
    @Environment(\.dismiss) private var dismiss

    init(coordinator: MatchCoordinator, club: Club) {
        self.coordinator = coordinator
        _editing = State(initialValue: GameState(gameMode: .manageClub, clubs: [club], userClubId: club.id))
    }

    var body: some View {
        NavigationStack {
            TacticsView(inMatch: true)
                .stadiumBackground()
                .navigationTitle("Tactics")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            if let tactics = editing.userClub?.tactics {
                                if coordinator.role == .host {
                                    coordinator.applyHostTactics(tactics)
                                } else {
                                    coordinator.submitGuestTactics(tactics)
                                }
                            }
                            dismiss()
                        }
                    }
                }
        }
        .environment(editing)
    }
}
