import Foundation

public enum MultiRunLink: Equatable, Sendable {
    case open(UUID), show

    public static func parse(_ url: URL, profiles: [Profile]) -> MultiRunLink? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "multirun",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/" else { return nil }
        let items = parts.queryItems ?? []
        switch parts.host?.lowercased() {
        case "show":
            return items.isEmpty ? .show : nil
        case "open":
            guard items.count == 1, items[0].name == "profile", let value = items[0].value,
                  let id = UUID(uuidString: value), profiles.contains(where: { $0.id == id }) else { return nil }
            return .open(id)
        default:
            return nil
        }
    }
}
