import Foundation

public struct SharedWorldInfo: Codable, Identifiable, Equatable {
    public var id: String
    public var myClubId: UUID
    public var myClubName: String
    public var opponentClubId: UUID
    public var opponentClubName: String
    public var opponentPlayerName: String
    public var lastDate: String
    public var createdAt: Date
    public var lastPlayedAt: Date

    public init(id: String, myClubId: UUID, myClubName: String,
                opponentClubId: UUID, opponentClubName: String,
                opponentPlayerName: String, lastDate: String) {
        self.id = id
        self.myClubId = myClubId
        self.myClubName = myClubName
        self.opponentClubId = opponentClubId
        self.opponentClubName = opponentClubName
        self.opponentPlayerName = opponentPlayerName
        self.lastDate = lastDate
        self.createdAt = Date()
        self.lastPlayedAt = Date()
    }
}

public final class SharedWorldStore {
    public static let shared = SharedWorldStore()

    private let fileURL: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("shared_worlds.json")
    }()

    private init() {}

    public func loadAll() -> [SharedWorldInfo] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let worlds = try? decoder.decode([SharedWorldInfo].self, from: data) else {
            return []
        }
        return worlds.sorted { $0.lastPlayedAt > $1.lastPlayedAt }
    }

    public func save(_ world: SharedWorldInfo) {
        var worlds = loadAll()
        if let idx = worlds.firstIndex(where: { $0.id == world.id }) {
            worlds[idx] = world
        } else {
            worlds.insert(world, at: 0)
        }
        write(worlds)
    }

    public func update(id: String, lastDate: String) {
        var worlds = loadAll()
        if let idx = worlds.firstIndex(where: { $0.id == id }) {
            worlds[idx].lastDate = lastDate
            worlds[idx].lastPlayedAt = Date()
            write(worlds)
        }
    }

    public func delete(id: String) {
        var worlds = loadAll()
        worlds.removeAll { $0.id == id }
        write(worlds)
        SaveManager.shared.deleteSharedWorld(id: id)
    }

    private func write(_ worlds: [SharedWorldInfo]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(worlds) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
