import Foundation

public enum ApplicationBundle {
    public static var url: URL { containing(Bundle.main.executableURL ?? Bundle.main.bundleURL) ?? Bundle.main.bundleURL }
    public static func containing(_ executable: URL) -> URL? {
        var file = executable
        while file.path != "/" {
            if file.pathExtension == "app" { return file }
            file.deleteLastPathComponent()
        }
        return nil
    }
    public static func version(at app: URL) -> String { ClientLocator.info(app)?["CFBundleShortVersionString"] as? String ?? "1.0.0" }

}

@MainActor
public struct UpdateServices {
    public let target: URL
    public let version: String
    public let support: URL
    public let packages: UpdatePackageInstaller
    public let relauncher: any UpdateRelaunching

    public init(paths: MultiRunPaths, options: DevelopmentOptions) {
        target = options.applicationURL; version = ApplicationBundle.version(at: target); support = paths.support
        let configuration = UpdateConfiguration(publicKey: options.updatePublicKey, target: target, environment: options.updateEnvironment)
        let loader: any UpdateLoading, installer: any UpdateInstalling
        if (paths.isIsolated || options.isIsolated) && !options.realUpdateTesting {
            let recorder = SystemCallRecorder(file: paths.systemCalls)
            loader = RecordingUpdateLoader(recorder: recorder); installer = RecordingUpdateInstaller(recorder: recorder)
            relauncher = RecordingUpdateRelauncher(recorder: recorder)
        } else {
            loader = SystemUpdateLoader()
            installer = SystemUpdateInstaller(runner: SystemCommandRunner())
            var environment: [String: String] = [:]
            if options.realUpdateTesting {
                // 新进程也必须留在隔离根目录，不能因启动环境已清洗而读到真实账号。
                environment = options.updateEnvironment
                for (client, app) in options.applications { environment["MULTIRUN_\(client.rawValue.uppercased())_APP"] = app.path }
            }
            relauncher = SystemUpdateRelauncher(relaunchEnvironment: environment)
        }
        packages = UpdatePackageInstaller(configuration: configuration, loader: loader, installer: installer, team: CodeSignature.team(at: target))
    }

    public func updater(preferences: UpdatePreferences, restorePendingUpdate: Bool = true) -> Updater {
        Updater(version: version, target: target, support: support, preferences: preferences, packages: packages, relauncher: relauncher, restorePendingUpdate: restorePendingUpdate)
    }
    public func beginLaunch(process: ProcessIdentity) throws {
        do { _ = try PreparedUpdate.reconcile(support: support, app: target, version: version, replace: packages.installer.replace) }
        catch FileLockFailure.busy {}
        try PreparedUpdate.beginLaunch(support: support, app: target, version: version, process: process)
    }
    public func confirmLaunchIfAvailable() throws { try PreparedUpdate.confirmLaunchIfAvailable(support: support, app: target, version: version) }
    public func confirmLaunch() async throws { try await PreparedUpdate.confirmLaunch(support: support, app: target, version: version) }
}
