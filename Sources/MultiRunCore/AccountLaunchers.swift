import AppKit
import ImageIO

@MainActor
public final class AccountLaunchers {
    public private(set) var applications: [UUID: URL] = [:]
    public let dock: DockTiles
    private let store: ProfileStore
    private let locator: ClientLocator
    private let launchers: LauncherStore
    private let makeIcon: @MainActor (Profile, URL) throws -> Data
    private var docked: Set<UUID> = []
    private var icons: [UUID: (String, Data)] = [:]
    private var dockFailureReported = false

    public init(store: ProfileStore, locator: ClientLocator, launchers: LauncherStore, dock: DockTiles,
                makeIcon: @escaping @MainActor (Profile, URL) throws -> Data = AccountLaunchers.icon) {
        self.store = store; self.locator = locator; self.launchers = launchers; self.dock = dock; self.makeIcon = makeIcon
    }
    public convenience init(store: ProfileStore, locator: ClientLocator) {
        let recorder = SystemCallRecorder(file: store.paths.systemCalls)
        let launchers = LauncherStore(root: store.paths.launchers, system: store.paths.isIsolated ? RecordingLauncherSystem(recorder: recorder) : MacLauncherSystem())
        let dock = DockTiles(ownedApplications: [], system: store.paths.isIsolated ? RecordingDockSystem(recorder: recorder) : MacDockSystem())
        self.init(store: store, locator: locator, launchers: launchers, dock: dock)
    }
    @discardableResult
    // enabled 是总开关，每个分身可以单独覆盖它。
    public func synchronize(enabled: Bool) throws -> [String] {
        let profiles = try store.load()
        locator.refresh()
        let before = try launchers.installed().values.flatMap { $0 }
        var definitions: [LauncherDefinition] = [], notices: [String] = []
        var preserve: Set<UUID> = []
        for profile in profiles where profile.launcher ?? enabled {
            guard let official = locator.find(profile.client) else {
                preserve.insert(profile.id)
                notices.append(L("没有找到 \(ClientSpec(profile.client).applicationName)，暂时无法生成它的启动器。", "\(ClientSpec(profile.client).applicationName) wasn’t found, so its launcher can’t be created yet."))
                continue
            }
            let plan = try LaunchPlan(profile: profile, applicationURL: official.url, directories: store.directories(for: profile))
            let info = ClientLocator.info(official.url) ?? [:]
            let version = ClientLocator.versionStamp(info)
            let stamp = "\(official.url.path):\(version):\(profile.color):\(profile.initial)"
            if icons[profile.id]?.0 != stamp { icons[profile.id] = (stamp, try makeIcon(profile, official.url)) }
            definitions.append(LauncherDefinition(id: profile.id, client: profile.client, name: profile.name, launcherName: profile.launcherName,
                                                  application: official.url, arguments: plan.arguments, environment: plan.environment, icon: icons[profile.id]!.1,
                                                  copyDirectory: profile.origin == .system ? nil : store.paths.runtimes.appendingPathComponent(profile.id.uuidString)))
        }
        let result = try launchers.sync(definitions, preserving: preserve)
        let after = try launchers.installed().values.flatMap { $0 }
        dock.includeOwnedApplications(before + after)
        applications = result.applications
        if !result.moved.isEmpty || !result.removed.isEmpty || !result.rewritten.isEmpty {
            try dock.update(moved: result.moved, removed: result.removed, refresh: result.rewritten)
        }
        try refreshDockState()
        icons = icons.filter { key, _ in profiles.contains { $0.id == key } }
        return Array(Set(notices + result.notices)).sorted()
    }
    public func refreshDockState() throws {
        // 一个启动器都没有时不用读程序坞。
        guard !applications.isEmpty else { docked = []; return }
        do {
            let paths = try dock.paths()
            docked = Set(applications.compactMap { paths.contains($0.value.standardizedFileURL.path) ? $0.key : nil })
            dockFailureReported = false
        } catch {
            guard !dockFailureReported else { return }
            dockFailureReported = true
            throw error
        }
    }
    public func isDocked(_ profile: Profile) throws -> Bool { docked.contains(profile.id) }
    public func addToDock(_ profile: Profile) throws {
        guard let app = applications[profile.id] else { throw MultiRunError(L("没有找到这个分身的启动器，请检查生成启动器时的提示。", "This profile has no launcher. Check the messages from when launchers were created.")) }
        try dock.add(app); try refreshDockState()
    }
    public func removeFromDock(_ profile: Profile) throws {
        guard let app = applications[profile.id] else { return }
        try dock.update(removed: [app]); try refreshDockState()
    }
    public func prepareForTermination() throws { try dock.restorePending() }

    public static func icon(_ profile: Profile, _ application: URL) throws -> Data {
        let image = ProfileIcon.image(base: ProfileIcon.baseImage(for: application), color: profile.color, initial: profile.initial)
        let data = NSMutableData()
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        var sizes: Set<Int> = []
        let representations = bitmaps.filter { sizes.insert($0.pixelsWide).inserted }
        guard let destination = CGImageDestinationCreateWithData(data, "com.apple.icns" as CFString, representations.count, nil) else {
            throw MultiRunError(L("无法生成启动器图标，请重试。", "Couldn’t create the launcher icon. Try again."))
        }
        for rep in representations { if let image = rep.cgImage { CGImageDestinationAddImage(destination, image, nil) } }
        guard CGImageDestinationFinalize(destination) else { throw MultiRunError(L("无法编码启动器图标，请重试。", "Couldn’t encode the launcher icon. Try again.")) }
        return data as Data
    }
}
