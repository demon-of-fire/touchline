import Foundation

public enum PlayerRole: String, Codable, Hashable {
    case host
    case guest
}

public struct RoomInfo: Codable, Hashable {
    public var code: String
    public var role: PlayerRole
    public var hostName: String
    public var guestName: String?
}

// MARK: - Wire Protocol

/// Messages exchanged between two players over the relay server.
/// Encoded as `{"type": "<case>", ...fields}` so the Go server can
/// forward them without parsing the payload.
public enum MultiplayerMessage: Codable, Hashable {

    // Room lifecycle
    case hello(name: String, role: PlayerRole)
    case opponentJoined(name: String)
    case opponentLeft
    case roomFull

    // Club selection (1v1)
    case clubSelected(clubId: UUID, clubName: String, clubShortName: String, clubJSON: Data)
    case ready

    /// Host: both clubs are ready, so this match starts.
    case duelReady(fixtureId: UUID)
    /// A `MatchMessage` of a match between the two players, packed.
    case match(data: Data)

    // Shared world
    case worldReady(worldId: String)
    case worldClubSelected(clubId: UUID)
    /// A `WorldPatch`: what one player has just changed, packed.
    case worldPatch(data: Data)
    /// Ready to move the calendar on from `turn` (or not any more).
    case dayReady(turn: Int, ready: Bool)
    /// The whole world at `turn`. Empty data means it is on the server.
    case worldSnapshot(data: Data, turn: Int, senderHoldsTurn: Bool)
    /// Sent when both players are connected, to find the newer copy.
    case worldStatus(turn: Int, holdsTurn: Bool)

    /// One player's move in talks over a transfer between the two clubs.
    case transferOffer(offerJSON: Data)

    /// What this player is doing now: a packed `FriendStatus`.
    case friendStatus(data: Data)
    case chat(message: String)

    // Utility
    case ping
    case pong
    case error(message: String)

    // MARK: - Envelope Coding

    private enum CodingKeys: String, CodingKey {
        case type
        case name, role, clubId, clubName, clubShortName
        case fixtureId, data, ready
        case worldId, message
        case clubJSON, snapshotJSON, turn, holdsTurn, offerJSON
    }

    private var typeName: String {
        switch self {
        case .hello: return "hello"
        case .opponentJoined: return "opponentJoined"
        case .opponentLeft: return "opponentLeft"
        case .roomFull: return "roomFull"
        case .clubSelected: return "clubSelected"
        case .ready: return "ready"
        case .duelReady: return "duelReady"
        case .match: return "match"
        case .worldPatch: return "worldPatch"
        case .dayReady: return "dayReady"
        case .worldReady: return "worldReady"
        case .worldClubSelected: return "worldClubSelected"
        case .worldSnapshot: return "worldSnapshot"
        case .worldStatus: return "worldStatus"
        case .transferOffer: return "transferOffer"
        case .friendStatus: return "friendStatus"
        case .chat: return "chat"
        case .ping: return "ping"
        case .pong: return "pong"
        case .error: return "error"
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(typeName, forKey: .type)
        switch self {
        case .hello(let name, let role):
            try c.encode(name, forKey: .name)
            try c.encode(role, forKey: .role)
        case .opponentJoined(let name):
            try c.encode(name, forKey: .name)
        case .opponentLeft, .roomFull, .ready, .ping, .pong:
            break
        case .worldSnapshot(let data, let turn, let holds):
            try c.encode(data, forKey: .snapshotJSON)
            try c.encode(turn, forKey: .turn)
            try c.encode(holds, forKey: .holdsTurn)
        case .worldStatus(let turn, let holds):
            try c.encode(turn, forKey: .turn)
            try c.encode(holds, forKey: .holdsTurn)
        case .transferOffer(let offer):
            try c.encode(offer, forKey: .offerJSON)
        case .clubSelected(let id, let name, let short, let club):
            try c.encode(club, forKey: .clubJSON)
            try c.encode(id, forKey: .clubId)
            try c.encode(name, forKey: .clubName)
            try c.encode(short, forKey: .clubShortName)
        case .duelReady(let id):
            try c.encode(id, forKey: .fixtureId)
        case .match(let data), .worldPatch(let data), .friendStatus(let data):
            try c.encode(data, forKey: .data)
        case .dayReady(let turn, let ready):
            try c.encode(turn, forKey: .turn)
            try c.encode(ready, forKey: .ready)
        case .worldReady(let id):
            try c.encode(id, forKey: .worldId)
        case .worldClubSelected(let id):
            try c.encode(id, forKey: .clubId)
        case .error(let msg), .chat(let msg):
            try c.encode(msg, forKey: .message)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "hello":
            self = .hello(name: try c.decode(String.self, forKey: .name),
                          role: try c.decode(PlayerRole.self, forKey: .role))
        case "opponentJoined":
            self = .opponentJoined(name: try c.decode(String.self, forKey: .name))
        case "opponentLeft": self = .opponentLeft
        case "roomFull": self = .roomFull
        case "clubSelected":
            self = .clubSelected(clubId: try c.decode(UUID.self, forKey: .clubId),
                                 clubName: try c.decode(String.self, forKey: .clubName),
                                 clubShortName: try c.decode(String.self, forKey: .clubShortName),
                                 clubJSON: try c.decode(Data.self, forKey: .clubJSON))
        case "ready": self = .ready
        case "duelReady": self = .duelReady(fixtureId: try c.decode(UUID.self, forKey: .fixtureId))
        case "match": self = .match(data: try c.decode(Data.self, forKey: .data))
        case "worldPatch": self = .worldPatch(data: try c.decode(Data.self, forKey: .data))
        case "dayReady":
            self = .dayReady(turn: try c.decode(Int.self, forKey: .turn), ready: try c.decode(Bool.self, forKey: .ready))
        case "worldReady":
            self = .worldReady(worldId: try c.decode(String.self, forKey: .worldId))
        case "worldClubSelected":
            self = .worldClubSelected(clubId: try c.decode(UUID.self, forKey: .clubId))
        case "worldSnapshot":
            self = .worldSnapshot(data: try c.decode(Data.self, forKey: .snapshotJSON),
                                  turn: try c.decode(Int.self, forKey: .turn),
                                  senderHoldsTurn: try c.decode(Bool.self, forKey: .holdsTurn))
        case "worldStatus":
            self = .worldStatus(turn: try c.decode(Int.self, forKey: .turn),
                                holdsTurn: try c.decode(Bool.self, forKey: .holdsTurn))
        case "transferOffer":
            self = .transferOffer(offerJSON: try c.decode(Data.self, forKey: .offerJSON))
        case "friendStatus": self = .friendStatus(data: try c.decode(Data.self, forKey: .data))
        case "chat": self = .chat(message: try c.decode(String.self, forKey: .message))
        case "ping": self = .ping
        case "pong": self = .pong
        case "error":
            self = .error(message: try c.decode(String.self, forKey: .message))
        default:
            self = .error(message: "Unknown message type: \(type)")
        }
    }
}
