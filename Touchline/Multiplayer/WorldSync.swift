import Foundation

public final class WorldSync {

    private let room: RoomManager
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(room: RoomManager) {
        self.room = room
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

    // MARK: - Day Sync

    /// The advancing player sends the day's match results after simulating.
    public func sendDayResult(_ results: DayResults) {
        guard let data = try? encoder.encode(results) else { return }
        room.send(.dayResult(dayJSON: data))
    }

    /// Parse a received day result.
    public func decodeDayResult(from data: Data) -> DayResults? {
        try? decoder.decode(DayResults.self, from: data)
    }

    public func sendTurnPassed() {
        room.send(.turnPassed)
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

/// A day's worth of simulation results, sent from the advancing player
/// to the other so they can apply it locally.
public struct DayResults: Codable {
    public var date: String
    public var matchResults: [MatchResult]
    public var transfers: [TransferRecord]
    public var injuries: [PlayerInjuryUpdate]
    public var news: [NewsItem]

    public init(date: String, matchResults: [MatchResult] = [],
                transfers: [TransferRecord] = [], injuries: [PlayerInjuryUpdate] = [],
                news: [NewsItem] = []) {
        self.date = date
        self.matchResults = matchResults
        self.transfers = transfers
        self.injuries = injuries
        self.news = news
    }
}

public struct PlayerInjuryUpdate: Codable {
    public var playerId: UUID
    public var clubId: UUID
    public var weeksOut: Int

    public init(playerId: UUID, clubId: UUID, weeksOut: Int) {
        self.playerId = playerId
        self.clubId = clubId
        self.weeksOut = weeksOut
    }
}
