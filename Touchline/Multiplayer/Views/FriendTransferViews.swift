import SwiftUI

/// One line about the friend's latest move, over whatever is on screen.
struct FriendNotice: Identifiable, Equatable {
    let id = UUID()
    var offerId: UUID?
    let text: String
}

/// Shows the friend's latest move in transfer talks, with a way to answer.
struct FriendNoticeBanner: View {
    @Environment(GameState.self) private var gameState
    @State private var openOffer: OpenOffer?

    private struct OpenOffer: Identifiable { let id: UUID }

    var body: some View {
        VStack {
            if gameState.sharedWorldId != nil, let world = gameState.worldCoordinator, let notice = world.notice {
                let mine = gameState.pendingTransferOffers.first { $0.id == notice.offerId }.map(gameState.isMyMove) ?? false
                VStack(alignment: .leading, spacing: 10) {
                    Text(notice.text)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 10) {
                        if mine {
                            Button("Answer") {
                                openOffer = notice.offerId.map { OpenOffer(id: $0) }
                                world.notice = nil
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Button(mine ? "Later" : "OK") { world.notice = nil }
                            .buttonStyle(.bordered)
                            .tint(.white)
                    }
                    .font(.subheadline)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(hex: "103036")))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(hex: "FFC857"), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                .padding(.horizontal, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onChange(of: notice.id, initial: true) { _, _ in
                    AccessibilityNotification.Announcement(notice.text).post()
                }
                // News goes by itself; talks wait for an answer.
                .task(id: notice.id) {
                    guard notice.offerId == nil else { return }
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled, world.notice?.id == notice.id { world.notice = nil }
                }
            }
            Spacer(minLength: 0)
        }
        .animation(.easeOut(duration: 0.25), value: gameState.worldCoordinator?.notice)
        .sheet(item: $openOffer) { open in
            FriendTalkView(offerId: open.id).environment(gameState)
        }
    }
}

/// The state of talks with a friend, and the button for the next move.
struct FriendOfferButtons: View {
    @Environment(GameState.self) private var gameState
    let offer: TransferOffer
    @State private var open = false

    static func status(_ offer: TransferOffer) -> String {
        if !offer.isLive { return offer.status == .completed ? "The deal is done" : offer.status == .rejected ? "The offer was refused" : "The talks are over" }
        switch (offer.isIncoming, offer.status) {
        case (true, .pending): return "Your friend is waiting for your answer"
        case (true, .counterOffer): return "Waiting for your friend to answer your terms"
        case (true, _): return "Agreed. Your friend is finishing the deal"
        case (false, .pending): return "Waiting for your friend's answer"
        case (false, .counterOffer): return "Your friend named their terms"
        case (false, .personalTerms): return "Fee agreed. Offer him a contract"
        default: return "Agreed. Complete the deal"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.status(offer)).font(.caption).foregroundStyle(.secondary)
            Button(gameState.isMyMove(offer) ? "Answer" : "View Talks") { open = true }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $open) {
            FriendTalkView(offerId: offer.id).environment(gameState)
        }
    }
}

/// Talks over one player, from either side.
struct FriendTalkView: View {
    @Environment(GameState.self) private var gameState
    @Environment(\.dismiss) private var dismiss
    let offerId: UUID
    @State private var asking: Double = 0
    @State private var changingTerms = false

    private var offer: TransferOffer? { gameState.pendingTransferOffers.first { $0.id == offerId } }

    var body: some View {
        NavigationStack {
            Group {
                if let offer, let player = gameState.player(withId: offer.playerId)?.player {
                    talks(offer, player)
                } else {
                    ContentUnavailableView("Talks Closed", systemImage: "xmark.seal")
                }
            }
            .stadiumBackground()
            .navigationTitle("Transfer Talks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }

    private func talks(_ offer: TransferOffer, _ player: Player) -> some View {
        let friend = gameState.club(withId: offer.isIncoming ? offer.toClubId : offer.fromClubId)
        return ScrollView {
            VStack(spacing: 14) {
                Text(player.fullName.uppercased()).font(.gfDisplay(20)).multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    if let friend { CrestView(club: friend, size: 18) }
                    Text(friend?.name ?? "Your friend").font(.headline)
                }
                FaceView(player: player, size: 110, style: .full)
                    .frame(width: 170, height: 190)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                HStack(spacing: 14) {
                    GFValuePill(title: "Market value", value: Player.formatCurrency(player.value))
                    GFValuePill(title: "Salary", value: "\(Player.formatCurrency(player.wage))/w")
                }
                .gfCard(padding: 14)
                VStack(spacing: 6) {
                    Text(offer.isLoan ? "LOAN TERMS" : offer.status == .counterOffer ? "ASKING PRICE" : "THE OFFER").font(.gfLabel(14))
                    Text(gameState.friendDealText(offer)).font(.headline).multilineTextAlignment(.center)
                    Text(FriendOfferButtons.status(offer))
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .gfCard(padding: 14)
                if offer.isLive { actions(offer, player) }
            }
            .padding()
            .padding(.bottom, 30)
        }
        // Here rather than on a button: the buttons change with every answer.
        .sheet(isPresented: $changingTerms) {
            if offer.isLoan {
                LoanNegotiationView(playerId: offer.playerId, lendOfferId: offer.isIncoming ? offer.id : nil).environment(gameState)
            } else {
                NavigationStack { NegotiationView(onClose: { changingTerms = false }) }.environment(gameState)
            }
        }
        .onAppear { if asking == 0 { asking = Double(max(offer.fee, player.value)) } }
    }

    @ViewBuilder
    private func actions(_ offer: TransferOffer, _ player: Player) -> some View {
        if offer.isIncoming, offer.status == .pending {
            Button("Accept") {
                gameState.acceptIncomingOffer(offerId: offer.id)
                save()
            }
            .buttonStyle(.gfPrimary)
            if offer.isLoan {
                Button("Name Your Terms") { changingTerms = true }
                    .buttonStyle(.gfOutline)
            } else {
                let step = max(50_000, (Double(player.value) / 20 / 50_000).rounded() * 50_000)
                VStack(spacing: 10) {
                    Text("YOUR PRICE").font(.gfLabel(14))
                    GFValueSlider(value: $asking, step: step,
                                  range: Double(offer.fee)...max(Double(offer.fee) + step * 10, Double(player.value) * 4),
                                  label: "Your asking price") { Player.formatCurrency(Int($0)) }
                    Button("Ask for \(Player.formatCurrency(Int(asking)))") {
                        gameState.counterFriendBid(offerId: offer.id, askingFee: Int(asking))
                        save()
                    }
                    .buttonStyle(.gfSolid)
                    .disabled(Int(asking) <= offer.fee)
                }
                .gfCard(padding: 14)
            }
            Button("Refuse") {
                gameState.rejectIncomingOffer(offerId: offer.id)
                save()
            }
            .buttonStyle(.gfDanger)
        } else {
            if !offer.isIncoming, offer.status != .pending {
                if gameState.waitsForFriendTurn {
                    Text(GameState.notYourTurn).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else if offer.status == .counterOffer {
                    Button("Accept Their Terms") {
                        gameState.acceptCounter(offerId: offer.id)
                        save()
                    }
                    .buttonStyle(.gfPrimary)
                } else if offer.status == .accepted {
                    Button("Complete Loan") {
                        gameState.completeFriendLoan(offerId: offer.id)
                        save()
                    }
                    .buttonStyle(.gfPrimary)
                }
                if !gameState.waitsForFriendTurn, offer.status == .counterOffer || offer.status == .personalTerms {
                    Button(offer.status == .personalTerms ? "Offer Him a Contract" : "Change Your Offer") {
                        gameState.negotiationTargetPlayerId = offer.playerId
                        changingTerms = true
                    }
                    .buttonStyle(.gfOutline)
                }
            }
            Button("End Talks") {
                gameState.withdrawOffer(offerId: offer.id)
                save()
            }
            .buttonStyle(.gfDanger)
        }
    }

    private func save() { try? SaveManager.shared.autoSave(gameState: gameState) }
}
