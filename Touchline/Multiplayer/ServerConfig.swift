import Foundation

public enum ServerConfig {
    #if DEBUG
    public static var baseURL = "http://localhost:8080"
    #else
    public static var baseURL = "https://132-145-17-30.sslip.io"
    #endif

    static var roomsURL: URL { URL(string: "\(baseURL)/rooms")! }

    static func wsURL(code: String, name: String) -> URL {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        let scheme = baseURL.hasPrefix("https") ? "wss" : "ws"
        let host = baseURL
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        return URL(string: "\(scheme)://\(host)/rooms/\(code)/ws?name=\(encoded)")!
    }

    static func worldURL(id: String) -> URL {
        URL(string: "\(baseURL)/worlds/\(id)")!
    }

    static func worldWSURL(id: String, name: String) -> URL {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        let scheme = baseURL.hasPrefix("https") ? "wss" : "ws"
        let host = baseURL
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        return URL(string: "\(scheme)://\(host)/worlds/\(id)/ws?name=\(encoded)")!
    }
}
