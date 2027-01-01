import Foundation

public final class WorldSync {

    private let room: RoomManager
    public init(room: RoomManager) {
        self.room = room
    }

    // MARK: - Small messages

    static func encode<T: Encodable>(_ value: T) -> Data? {
        (try? JSONEncoder().encode(value)).map(SaveManager.pack)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        (try? SaveManager.unpack(data)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    // MARK: - Upload / Download World

    /// `snapshot` must be a copy that nothing else changes.
    public static func pack(_ snapshot: GameState) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return SaveManager.pack(try encoder.encode(snapshot))
        }.value
    }

    public static func unpack(_ compressed: Data) async throws -> GameState {
        try await Task.detached(priority: .userInitiated) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(GameState.self, from: SaveManager.unpack(compressed))
        }.value
    }

    public func upload(_ compressed: Data, worldId: String) async throws {
        var request = URLRequest(url: ServerConfig.worldURL(id: worldId))
        request.httpMethod = "PUT"
        request.httpBody = compressed
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw WorldSyncError.uploadFailed
        }
    }

    public func download(worldId: String) async throws -> GameState {
        let url = ServerConfig.worldURL(id: worldId)
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw WorldSyncError.downloadFailed
        }
        return try await Self.unpack(data)
    }

    public func sendWorldReady(worldId: String) {
        room.send(.worldReady(worldId: worldId))
    }

    public func sendClubSelected(clubId: UUID) {
        room.send(.worldClubSelected(clubId: clubId))
    }

    public enum WorldSyncError: Error {
        case uploadFailed
        case downloadFailed
    }
}
