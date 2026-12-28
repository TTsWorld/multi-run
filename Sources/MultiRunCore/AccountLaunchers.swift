import AppKit

@MainActor
public final class AccountLaunchers {
    private struct IconKey: Equatable {
        let application: String
        let version: String
        let color: Int
        let initial: String
    }
    private struct CachedIcon {
        let key: IconKey
        let data: Data
    }
    private let store: ProfileStore
    private let locator: ClientLocator
    private let launchers: LauncherStore
    private let makeIcon: @MainActor (Profile, URL) throws -> Data
    private var icons: [UUID: CachedIcon] = [:]
    private var docked: Set<UUID> = []
    private var dockReadFailed = false
    public private(set) var applications: [UUID: URL] = [:]
    public let dock: DockTiles

    public init(store: ProfileStore, locator: ClientLocator, launchers: LauncherStore, dock: DockTiles,
                makeIcon: @escaping @MainActor (Profile, URL) throws -> Data = AccountLaunchers.icon) {
        self.store = store; self.locator = locator; self.launchers = launchers; self.dock = dock; self.makeIcon = makeIcon
    }

    public convenience init(store: ProfileStore, locator: ClientLocator) {
        let recorder = SystemCallRecorder(file: store.paths.systemCalls)
        let launcherSystem: LauncherSystem = store.paths.isIsolated ? RecordingLauncherSystem(recorder: recorder) : MacLauncherSystem()
        let dockSystem: DockSystem = store.paths.isIsolated ? RecordingDockSystem(recorder: recorder) : MacDockSystem()
        self.init(store: store, locator: locator, launchers: LauncherStore(root: store.paths.launchers, system: launcherSystem),
                  dock: DockTiles(ownedApplications: [], system: dockSystem))
    }

    @discardableResult
    public func synchronize(enabled: Bool) throws -> [String] {
        let outcome = try store.withLoadedProfiles { profiles -> LauncherSyncResult in
            let installed = try launchers.installed()
            dock.includeOwnedApplications(installed.values.flatMap { $0 })
            icons = icons.filter { entry in profiles.contains { $0.id == entry.key } }
            locator.refresh()
            var desired: [LauncherDefinition] = []
            var preserving: Set<UUID> = []
            var notices: [String] = []
            for profile in profiles where profile.launcher ?? enabled {
                guard let official = locator.find(profile.client)?.url else {
                    let name = ClientSpec(profile.client).applicationName
                    notices.append(L("没有找到 \(name)，暂时无法生成它的启动器。", "\(name) wasn’t found, so its launcher can’t be created yet."))
                    preserving.insert(profile.id); continue
                }
                do {
                    let key = IconKey(application: official.path, version: ClientLocator.versionStamp(ClientLocator.info(official) ?? [:]),
                                      color: profile.color, initial: profile.initial)
                    let icon: Data
                    if let cached = icons[profile.id], cached.key == key { icon = cached.data }
                    else {
                        icon = try makeIcon(profile, official)
                        icons[profile.id] = CachedIcon(key: key, data: icon)
                    }
                    let plan = try LaunchPlan(profile: profile, applicationURL: official, directories: store.directories(for: profile))
                    let copies = profile.origin == .system ? nil : store.paths.runtimes.appendingPathComponent(profile.id.uuidString)
                    desired.append(LauncherDefinition(id: profile.id, client: profile.client, name: profile.name, launcherName: profile.launcherName,
                                                      application: official, arguments: plan.arguments, environment: plan.environment, icon: icon, copyDirectory: copies))
                } catch {
                    notices.append(error.localizedDescription); preserving.insert(profile.id)
                }
            }
            var outcome = try launchers.sync(desired, preserving: preserving)
            outcome.notices += notices
            return outcome
        }
        applications = outcome.applications
        dock.includeOwnedApplications(Array(applications.values))
        try dock.update(moved: outcome.moved, removed: outcome.removed, refresh: outcome.rewritten)
        try refreshDockState()
        return Array(Set(outcome.notices)).sorted()
    }

    public func refreshDockState() throws {
        guard !applications.isEmpty else { docked = []; dockReadFailed = false; return }
        do {
            let paths = Set(try dock.paths().map { FileSafety.realPath(URL(fileURLWithPath: $0)) })
            docked = Set(applications.filter { paths.contains(FileSafety.realPath($0.value)) }.keys)
            dockReadFailed = false
        } catch {
            guard !dockReadFailed else { return }
            dockReadFailed = true
            throw error
        }
    }

    public func isDocked(_ profile: Profile) throws -> Bool { docked.contains(profile.id) }

    public func addToDock(_ profile: Profile) throws {
        guard let application = applications[profile.id] else {
            throw MultiRunError(L("没有找到这个分身的启动器，请检查生成启动器时的提示。", "This profile has no launcher. Check the messages from when launchers were created."))
        }
        try dock.add(application)
        try refreshDockState()
    }

    public func removeFromDock(_ profile: Profile) throws {
        guard let application = applications[profile.id] else { return }
        try dock.update(removed: [application])
        try refreshDockState()
    }

    public func prepareForTermination() throws { try dock.restorePending() }

    public static func icon(_ profile: Profile, _ application: URL) throws -> Data {
        let base = ProfileIcon.baseImage(for: application)
        let formats = [(16, "icp4"), (32, "icp5"), (64, "ic12"), (128, "ic07"),
                       (256, "ic08"), (512, "ic09"), (1024, "ic10")]
        var chunks = Data()
        func length(_ value: Int) -> Data {
            var size = UInt32(value).bigEndian
            return withUnsafeBytes(of: &size) { Data($0) }
        }
        for (pixels, type) in formats {
            guard let image = ProfileIcon.bitmap(base: base, color: profile.color, initial: profile.initial, pixels: pixels) else { continue }
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw MultiRunError(L("无法编码启动器图标，请重试。", "Couldn’t encode the launcher icon. Try again."))
            }
            // ImageIO 直接编码 ICNS 会丢掉部分 Retina 尺寸。
            chunks.append(Data(type.utf8))
            chunks.append(length(png.count + 8))
            chunks.append(png)
        }
        guard !chunks.isEmpty else {
            throw MultiRunError(L("无法生成启动器图标，请重试。", "Couldn’t create the launcher icon. Try again."))
        }
        return Data("icns".utf8) + length(chunks.count + 8) + chunks
    }
}
