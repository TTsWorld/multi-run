import Foundation

public enum MultiRunLink: Equatable, Sendable {
    case open(UUID), show

    public static func parse(_ url: URL, profiles: [Profile]) -> MultiRunLink? {
        guard url.scheme?.lowercased() == "multirun", url.path.isEmpty || url.path == "/",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil, components.port == nil, components.fragment == nil else { return nil }
        let items = components.queryItems ?? []
        switch url.host?.lowercased() {
        case "open":
            guard items.count == 1, items[0].name == "profile", let text = items[0].value,
                  let id = UUID(uuidString: text), profiles.contains(where: { $0.id == id }) else { return nil }
            return .open(id)
        case "show": return items.isEmpty ? .show : nil
        default: return nil
        }
    }
}
