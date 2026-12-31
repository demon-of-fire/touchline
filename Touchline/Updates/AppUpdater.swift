import Foundation
import Observation
import UIKit

/// Finds newer builds on the Touchline server and installs them.
///
/// iOS only installs apps signed with the owner's certificate, so the server
/// signs each build for this phone. The key that unlocks the stored
/// certificate comes inside the app (UpdateToken.txt), put there when the
/// server signed it. iOS closes the app to replace it and does not reopen it.
@Observable
@MainActor
final class AppUpdater {
    static let shared = AppUpdater()

    struct Release: Decodable, Equatable {
        var version: String
        var build: Int
        var notes: String?
    }

    enum Phase: Equatable {
        case idle, checking, preparing, installing
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var latest: Release?
    /// Asks once per build; the menu row stays for later.
    var isPrompting = false

    @ObservationIgnored private var lastCheck = Date.distantPast
    private static let skippedKey = "gfSkippedUpdateBuild"
    private struct ServerError: LocalizedError, Decodable {
        var error: String
        var errorDescription: String? { error }
    }

    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    var build: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }
    var available: Release? { latest.flatMap { $0.build > build ? $0 : nil } }
    var isSetUp: Bool { token != nil }
    var isBusy: Bool { phase == .checking || phase == .preparing }

    private var token: String? {
        guard let url = Bundle.main.url(forResource: "UpdateToken", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    /// Where a certificate is uploaded, once. The app ID keeps the new copy
    /// installing over this one, so the saves stay.
    var setUpURL: URL {
        URL(string: "\(ServerConfig.baseURL)/updates#bundle=\(Bundle.main.bundleIdentifier ?? "")")!
    }

    /// Looks for a newer build: quietly on launch and return, or when asked.
    func check(asked: Bool = false) async {
        guard !UITestHarness.isActive, !isBusy, phase != .installing else { return }
        guard asked || Date().timeIntervalSince(lastCheck) > 600 else { return }
        lastCheck = Date()
        if asked { phase = .checking }
        do {
            let request = URLRequest(url: URL(string: "\(ServerConfig.baseURL)/updates/latest")!,
                                     cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            latest = try await fetch(request)
            phase = .idle
            if let available, asked || UserDefaults.standard.integer(forKey: Self.skippedKey) < available.build {
                isPrompting = true
            }
        } catch {
            phase = asked ? .failed("Could not check for updates. \(error.localizedDescription)") : .idle
        }
    }

    func later() {
        if let available { UserDefaults.standard.set(available.build, forKey: Self.skippedKey) }
        isPrompting = false
    }

    /// Saves the game, has the new build signed, and hands it to iOS.
    func install(saving gameState: GameState) async {
        guard !isBusy, let token else { return }
        phase = .preparing
        do {
            var request = URLRequest(url: URL(string: "\(ServerConfig.baseURL)/updates/install")!, timeoutInterval: 150)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["token": token, "bundle": Bundle.main.bundleIdentifier ?? ""])
            struct Reply: Decodable { var install: String }
            let reply: Reply = try await fetch(request)
            guard let url = URL(string: reply.install), url.scheme == "itms-services" else {
                throw ServerError(error: "The server sent an install link that is not valid.")
            }
            if gameState.hasStartedCareer { try SaveManager.shared.autoSaveNow(gameState: gameState) }
            guard await UIApplication.shared.open(url) else {
                throw ServerError(error: "iOS did not open the installer.")
            }
            phase = .installing
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func fetch<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw (try? JSONDecoder().decode(ServerError.self, from: data)) ?? ServerError(error: "The server did not answer.")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
