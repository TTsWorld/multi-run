import AppKit
import MultiRunCore

extension AppModel {
    func openRepository() { _ = userActions.open(URL(string: "https://github.com/TTsWorld/multi-run")!) }
    func openDownloadPage() { _ = userActions.open(UpdateConfiguration.downloadPage) }
    func openLicense() {
        let license = ApplicationBundle.url.appendingPathComponent("Contents/Resources/ThirdPartyNotices/MultiClaude/LICENSE")
        if !userActions.open(license) { report(L("无法打开许可文件，请在访达中显示 Multi-run 的包内容查看。", "Couldn’t open the license. To read it, show Multi-run’s package contents in Finder.")) }
    }
    func synchronizeLaunchers(settings value: AppSettings? = nil, userInitiated: Bool) {
        guard hasUsableSettings else { return }
        let value = value ?? settings
        do {
            let messages = try accountLaunchers.synchronize(enabled: value.launcherApps)
            launcherNotices = messages; updateNotices()
            if userInitiated && !messages.isEmpty { onNotice?() }
        } catch {
            launcherNotices = [error.localizedDescription]; updateNotices()
            if userInitiated { onNotice?() }
        }
    }
    func isDocked(_ profile: Profile) -> Bool { (try? accountLaunchers.isDocked(profile)) ?? false }
    func revealLauncher(_ profile: Profile) {
        if let url = accountLaunchers.applications[profile.id] { userActions.reveal(url) }
    }
}
