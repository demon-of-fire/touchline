import Foundation
import Observation

@Observable
public final class RoomManager: @unchecked Sendable {

    public enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected
        case error(String)
    }

    public private(set) var state: ConnectionState = .disconnected
    public private(set) var roomCode: String?
    public private(set) var role: PlayerRole?
    public private(set) var opponentName: String?
    public var playerName: String = "Player"
    private var connectedWorldId: String?

    private var webSocket: URLSessionWebSocketTask?
    private var session: URLSession?
    private var messageStream: AsyncStream<MultiplayerMessage>.Continuation?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectAttempts = 0
    private let maxReconnectAttempts = 3

    @ObservationIgnored
    public private(set) var messages: AsyncStream<MultiplayerMessage>!

    public init() {
        messages = nil
        setupStream()
    }

    private func setupStream() {
        messages = AsyncStream { continuation in
            self.messageStream = continuation
        }
    }

    deinit {
        disconnect()
    }

    // MARK: - Public API

    public func createRoom() async throws {
        state = .connecting
        let url = ServerConfig.roomsURL
        var request = URLRequest(url: url)
        request.httpMethod = "POST"

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            state = .error("Failed to create room")
            throw RoomError.createFailed
        }

        struct RoomResponse: Codable { let code: String }
        let room = try JSONDecoder().decode(RoomResponse.self, from: data)
        roomCode = room.code
        role = .host
        try await connectWebSocket(code: room.code)
    }

    public func joinRoom(code: String) async throws {
        state = .connecting
        roomCode = code
        role = .guest
        try await connectWebSocket(code: code)
    }

    public func connectToWorld(id: String) async throws {
        state = .connecting
        connectedWorldId = id
        role = nil
        opponentName = nil
        receiveTask?.cancel()
        webSocket?.cancel(with: .normalClosure, reason: nil)
        let url = ServerConfig.worldWSURL(id: id, name: playerName)
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        session = URLSession(configuration: config)
        webSocket = session!.webSocketTask(with: url)
        // The default 1 MB limit would drop the connection on a world snapshot.
        webSocket!.maximumMessageSize = 8 * 1024 * 1024
        webSocket!.resume()
        reconnectAttempts = 0
        state = .connected
        startReceiving()
        startPinging()
    }

    /// The other end of an in-memory connection. Only the automated checks
    /// use one, to run both players in one app.
    @ObservationIgnored private weak var partner: RoomManager?
    @ObservationIgnored private(set) var isLocal = false

    static func localPair() -> (host: RoomManager, guest: RoomManager) {
        let host = RoomManager(), guest = RoomManager()
        for (room, other, role, name) in [(host, guest, PlayerRole.host, "Guest"), (guest, host, .guest, "Host")] {
            room.partner = other
            room.isLocal = true
            room.role = role
            room.opponentName = name
            room.state = .connected
        }
        return (host, guest)
    }

    private func deliver(_ text: Data) {
        guard let message = try? JSONDecoder().decode(MultiplayerMessage.self, from: text) else { return }
        handleMessage(message)
        messageStream?.yield(message)
    }

    public func send(_ message: MultiplayerMessage) {
        if isLocal {
            if let data = try? JSONEncoder().encode(message) { partner?.deliver(data) }
            return
        }
        guard let ws = webSocket else { return }
        do {
            let data = try JSONEncoder().encode(message)
            guard let text = String(data: data, encoding: .utf8) else { return }
            ws.send(.string(text)) { error in
                if let error {
                    print("WS send error: \(error)")
                }
            }
        } catch {
            print("Encode error: \(error)")
        }
    }

    public func disconnect() {
        receiveTask?.cancel()
        receiveTask = nil
        pingTask?.cancel()
        pingTask = nil
        webSocket?.cancel(with: .normalClosure, reason: nil)
        webSocket = nil
        messageStream?.finish()
        state = .disconnected
        opponentName = nil
        roomCode = nil
        connectedWorldId = nil
        role = nil
        reconnectAttempts = 0
    }

    // MARK: - Private

    private func connectWebSocket(code: String) async throws {
        let url = ServerConfig.wsURL(code: code, name: playerName)
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        session = URLSession(configuration: config)
        webSocket = session!.webSocketTask(with: url)
        // The default 1 MB limit would drop the connection on a world snapshot.
        webSocket!.maximumMessageSize = 8 * 1024 * 1024
        webSocket!.resume()
        reconnectAttempts = 0
        state = .connected
        startReceiving()
        startPinging()
    }

    private func startReceiving() {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                guard let ws = self.webSocket else { return }
                do {
                    let wsMessage = try await ws.receive()
                    switch wsMessage {
                    case .string(let text):
                        guard let data = text.data(using: .utf8) else { continue }
                        let msg = try JSONDecoder().decode(MultiplayerMessage.self, from: data)
                        await MainActor.run { self.handleMessage(msg) }
                        self.messageStream?.yield(msg)
                    case .data(let data):
                        let msg = try JSONDecoder().decode(MultiplayerMessage.self, from: data)
                        await MainActor.run { self.handleMessage(msg) }
                        self.messageStream?.yield(msg)
                    @unknown default:
                        break
                    }
                } catch {
                    if !Task.isCancelled {
                        await self.attemptReconnect()
                    }
                    return
                }
            }
        }
    }

    private func startPinging() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                self?.webSocket?.sendPing { error in
                    if let error {
                        print("Ping error: \(error)")
                    }
                }
            }
        }
    }

    private func handleMessage(_ msg: MultiplayerMessage) {
        switch msg {
        case .hello(_, let assigned):
            if role == nil { role = assigned }
        case .opponentJoined(let name):
            opponentName = name
        case .opponentLeft:
            opponentName = nil
        default:
            break
        }
    }

    private func attemptReconnect() async {
        guard reconnectAttempts < maxReconnectAttempts else {
            state = .error("Connection lost")
            return
        }
        reconnectAttempts += 1
        let delay = UInt64(pow(2.0, Double(reconnectAttempts - 1)))
        state = .connecting
        try? await Task.sleep(for: .seconds(delay))
        do {
            if let wid = connectedWorldId {
                try await connectToWorld(id: wid)
            } else if let code = roomCode {
                try await connectWebSocket(code: code)
            } else {
                state = .error("Connection lost")
            }
        } catch {
            await attemptReconnect()
        }
    }

    public enum RoomError: Error {
        case createFailed
        case joinFailed
        case connectionLost
    }
}
