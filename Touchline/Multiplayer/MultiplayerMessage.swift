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

    // Match flow: host -> guest
    case matchSetup(homeClubId: UUID, awayClubId: UUID, seed: UInt64)
    case matchMinute(minute: Int, eventsJSON: Data, snapshotJSON: Data)
    case matchPaused(reason: String)
    case matchResumed
    case matchFinished(resultJSON: Data)

    // Match flow: guest -> host
    case tacticsUpdate(tacticsJSON: Data)

    // Shared world
    case worldReady(worldId: String)
    case worldClubSelected(clubId: UUID)
    case dayResult(dayJSON: Data)
    case turnPassed
    case worldSaved
    /// The whole world at `turn`. Empty data means it is on the server.
    case worldSnapshot(data: Data, turn: Int, senderHoldsTurn: Bool)
    /// Sent when both players are connected, to find the newer copy.
    case worldStatus(turn: Int, holdsTurn: Bool)

    /// One player's move in talks over a transfer between the two clubs.
    case transferOffer(offerJSON: Data)

    // Utility
    case ping
    case pong
    case error(message: String)

    // MARK: - Envelope Coding

    private enum CodingKeys: String, CodingKey {
        case type
        case name, role, clubId, clubName, clubShortName
        case homeClubId, awayClubId, seed
        case minute, eventsJSON, snapshotJSON
        case reason, resultJSON, tacticsJSON
        case worldId, dayJSON, message
        case clubJSON, turn, holdsTurn, offerJSON
    }

    private var typeName: String {
        switch self {
        case .hello: return "hello"
        case .opponentJoined: return "opponentJoined"
        case .opponentLeft: return "opponentLeft"
        case .roomFull: return "roomFull"
        case .clubSelected: return "clubSelected"
        case .ready: return "ready"
        case .matchSetup: return "matchSetup"
        case .matchMinute: return "matchMinute"
        case .matchPaused: return "matchPaused"
        case .matchResumed: return "matchResumed"
        case .matchFinished: return "matchFinished"
        case .tacticsUpdate: return "tacticsUpdate"
        case .worldReady: return "worldReady"
        case .worldClubSelected: return "worldClubSelected"
        case .dayResult: return "dayResult"
        case .turnPassed: return "turnPassed"
        case .worldSaved: return "worldSaved"
        case .worldSnapshot: return "worldSnapshot"
        case .worldStatus: return "worldStatus"
        case .transferOffer: return "transferOffer"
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
        case .opponentLeft, .roomFull, .ready, .matchResumed,
             .turnPassed, .worldSaved, .ping, .pong:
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
        case .matchSetup(let home, let away, let seed):
            try c.encode(home, forKey: .homeClubId)
            try c.encode(away, forKey: .awayClubId)
            try c.encode(seed, forKey: .seed)
        case .matchMinute(let min, let events, let snap):
            try c.encode(min, forKey: .minute)
            try c.encode(events, forKey: .eventsJSON)
            try c.encode(snap, forKey: .snapshotJSON)
        case .matchPaused(let reason):
            try c.encode(reason, forKey: .reason)
        case .matchFinished(let result):
            try c.encode(result, forKey: .resultJSON)
        case .tacticsUpdate(let tactics):
            try c.encode(tactics, forKey: .tacticsJSON)
        case .worldReady(let id):
            try c.encode(id, forKey: .worldId)
        case .worldClubSelected(let id):
            try c.encode(id, forKey: .clubId)
        case .dayResult(let data):
            try c.encode(data, forKey: .dayJSON)
        case .error(let msg):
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
        case "matchSetup":
            self = .matchSetup(homeClubId: try c.decode(UUID.self, forKey: .homeClubId),
                               awayClubId: try c.decode(UUID.self, forKey: .awayClubId),
                               seed: try c.decode(UInt64.self, forKey: .seed))
        case "matchMinute":
            self = .matchMinute(minute: try c.decode(Int.self, forKey: .minute),
                                eventsJSON: try c.decode(Data.self, forKey: .eventsJSON),
                                snapshotJSON: try c.decode(Data.self, forKey: .snapshotJSON))
        case "matchPaused":
            self = .matchPaused(reason: try c.decode(String.self, forKey: .reason))
        case "matchResumed": self = .matchResumed
        case "matchFinished":
            self = .matchFinished(resultJSON: try c.decode(Data.self, forKey: .resultJSON))
        case "tacticsUpdate":
            self = .tacticsUpdate(tacticsJSON: try c.decode(Data.self, forKey: .tacticsJSON))
        case "worldReady":
            self = .worldReady(worldId: try c.decode(String.self, forKey: .worldId))
        case "worldClubSelected":
            self = .worldClubSelected(clubId: try c.decode(UUID.self, forKey: .clubId))
        case "dayResult":
            self = .dayResult(dayJSON: try c.decode(Data.self, forKey: .dayJSON))
        case "turnPassed": self = .turnPassed
        case "worldSaved": self = .worldSaved
        case "worldSnapshot":
            self = .worldSnapshot(data: try c.decode(Data.self, forKey: .snapshotJSON),
                                  turn: try c.decode(Int.self, forKey: .turn),
                                  senderHoldsTurn: try c.decode(Bool.self, forKey: .holdsTurn))
        case "worldStatus":
            self = .worldStatus(turn: try c.decode(Int.self, forKey: .turn),
                                holdsTurn: try c.decode(Bool.self, forKey: .holdsTurn))
        case "transferOffer":
            self = .transferOffer(offerJSON: try c.decode(Data.self, forKey: .offerJSON))
        case "ping": self = .ping
        case "pong": self = .pong
        case "error":
            self = .error(message: try c.decode(String.self, forKey: .message))
        default:
            self = .error(message: "Unknown message type: \(type)")
        }
    }
}
