import SwiftUI

/// The update prompt: what is new, and one button to install it.
struct UpdateView: View {
    @Environment(GameState.self) private var gameState
    @Environment(\.openURL) private var openURL
    private var updater: AppUpdater { .shared }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let release = updater.available {
                        GFScreenTitle(title: "Update Ready", subtitle: "Version \(release.version), build \(release.build)")
                        if let notes = release.notes, !notes.isEmpty {
                            Text(notes)
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .gfCard(padding: 14)
                        }
                        progress
                        if updater.isSetUp {
                            Button(updater.phase == .installing ? "Install Again" : "Update Now") {
                                Task { await updater.install(saving: gameState) }
                            }
                            .buttonStyle(.gfPrimary)
                            .disabled(updater.isBusy)
                            Text("Your game is saved first. iOS asks you to confirm and closes Touchline to update it. Open it again when the icon has finished loading.")
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        } else {
                            Button("Set Up Updates") { openURL(updater.setUpURL) }
                                .buttonStyle(.gfPrimary)
                            Text("You do this once. The website signs Touchline with your certificate, so later updates install from here. Use the certificate you already use for Touchline, or iOS may refuse the update.")
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    } else {
                        GFScreenTitle(title: "Up to Date", subtitle: "Version \(updater.version), build \(updater.build)")
                    }
                }
                .padding()
            }
            .stadiumBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(updater.available == nil ? "Close" : "Later") { updater.later() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var progress: some View {
        switch updater.phase {
        case .checking, .preparing:
            HStack(spacing: 10) {
                ProgressView()
                Text(updater.phase == .checking ? "Checking..." : "Signing the update for your phone...")
            }
            .accessibilityElement(children: .combine)
        case .installing:
            Text("iOS is installing the update.").font(.subheadline.weight(.semibold))
        case .failed(let message):
            Text(message).font(.subheadline).foregroundStyle(Color.lossRed).multilineTextAlignment(.center)
        case .idle:
            EmptyView()
        }
    }
}

/// The settings row: this version, and a way to look for a newer one.
struct UpdateSettingsSection: View {
    @Environment(\.openURL) private var openURL
    private var updater: AppUpdater { .shared }

    var body: some View {
        Section(header: Text("Updates")) {
            LabeledContent("Version", value: "\(updater.version) (\(updater.build))")
            Button(updater.available == nil ? "Check for Updates" : "Install Version \(updater.available?.version ?? "")") {
                Task { await updater.check(asked: true) }
            }
            .disabled(updater.isBusy)
            if !updater.isSetUp {
                Button("Set Up Updates") { openURL(updater.setUpURL) }
            }
            if case .failed(let message) = updater.phase {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            } else if updater.latest != nil, updater.available == nil {
                Text("You have the newest version.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
