import SwiftUI

public struct ClubPickerView: View {
    @Environment(GameState.self) private var gameState
    let coordinator: MatchCoordinator

    private var allClubs: [Club] { coordinator.clubs }

    @State private var searchText = ""
    @State private var selectedLeague: LeagueTier?

    private var leagues: [LeagueTier] {
        Array(Set(allClubs.map { $0.leagueTier })).sorted()
    }

    private var filteredClubs: [Club] {
        var clubs = allClubs
        if let league = selectedLeague {
            clubs = clubs.filter { $0.leagueTier == league }
        }
        if !searchText.isEmpty {
            clubs = clubs.filter {
                $0.name.localizedCaseInsensitiveContains(searchText) ||
                $0.shortName.localizedCaseInsensitiveContains(searchText)
            }
        }
        return clubs.sorted { $0.reputation > $1.reputation }
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            if allClubs.isEmpty {
                ProgressView("Loading clubs...")
                    .tint(.white)
                    .frame(maxHeight: .infinity)
            } else {
                clubList
            }
        }
        .stadiumBackground()
        .navigationTitle("Pick Your Club")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Leave") { gameState.currentScreen = .multiplayer }
            }
        }
        .searchable(text: $searchText, prompt: "Search clubs")
    }

    private var header: some View {
        VStack(spacing: 10) {
            SetupStepHeader(step: 2, total: 3,
                            title: "Choose Your Club",
                            subtitle: "Pick the club you want to manage in this match.")

            if let code = coordinator.room.roomCode {
                VStack(spacing: 4) {
                    Text("ROOM CODE")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color(hex: "FFC857"))
                    Text(code)
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .speechSpellsOutCharacters()
                        .foregroundStyle(.white)
                }
                .padding(.vertical, 4)
            }

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("YOU")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color(hex: "FFC857"))
                    Text(coordinator.myClub?.name ?? "Not picked")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("OPPONENT")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color(hex: "FFC857"))
                    if coordinator.opponentClub != nil {
                        Text(coordinator.opponentReady ? "Ready" : "Has picked")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.green)
                    } else {
                        Text("Picking...")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 4)

            if coordinator.myClub != nil && coordinator.opponentClub != nil {
                Button {
                    coordinator.setReady()
                } label: {
                    Text(coordinator.iAmReady ? "You're ready" : "Ready")
                        .font(.system(size: 16, weight: .heavy, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.gfPrimary)
                .disabled(coordinator.iAmReady)
            }

            if coordinator.iAmReady && !coordinator.opponentReady {
                Text("Waiting for opponent to be ready...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
    }

    private var clubList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                // League filter.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterChip("All", selected: selectedLeague == nil) {
                            selectedLeague = nil
                        }
                        ForEach(leagues, id: \.self) { league in
                            filterChip(league.shortLabel, selected: selectedLeague == league) {
                                selectedLeague = league
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }

                ForEach(filteredClubs) { club in
                    clubRow(club)
                }
            }
            .padding(.bottom, 32)
        }
    }

    private func clubRow(_ club: Club) -> some View {
        let isMyPick = coordinator.myClub?.id == club.id
        let isOpponentPick = coordinator.opponentClub?.name == club.name
        let disabled = isOpponentPick || coordinator.iAmReady

        return Button {
            coordinator.selectClub(club)
        } label: {
            HStack(spacing: 12) {
                CrestView(club: club, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(club.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isMyPick ? Color(hex: "FFC857") : .white)
                    Text("\(club.leagueTier.shortLabel) · \(club.reputation) rep")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isMyPick {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color(hex: "FFC857"))
                } else if isOpponentPick {
                    Text("Taken")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .disabled(disabled)
        .opacity(disabled && !isMyPick ? 0.5 : 1)
        .accessibilityLabel("\(club.name). \(club.leagueTier.displayName). Reputation \(club.reputation)")
        .accessibilityAddTraits(isMyPick ? .isSelected : [])
    }

    private func filterChip(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.15)))
                .foregroundStyle(selected ? Color.gfNavy : .white)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
