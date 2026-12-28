import AppKit
import Combine
import MultiRunCore

extension AppModel {
    func saveServiceSettings(_ change: (inout AppSettings) -> Void) {
        do { try settingsStore.update(change) }
        catch { report(error.localizedDescription, userInitiated: false) }
    }
    func settingsChanged(_ change: (inout AppSettings) -> Void) {
        beginOperation()
        userOperation = true
        defer { userOperation = false }
        do { try settingsStore.update(change) }
        catch { report(error.localizedDescription) }
    }
    // 拨动总开关后全有或全没有，单独的选择一起清掉。设置文件被别处改动后重新读到的不走这里。
    func setLauncherApps(_ enabled: Bool) {
        guard enabled != settings.launcherApps else { return }
        // 先写总开关再清单独的选择：反过来时单独开着的启动器会先被删掉，程序坞图标回不来；设置写不进去时也不能动它们。
        settingsChanged { $0.launcherApps = enabled }
        guard settings.launcherApps == enabled else { return }
        // 清掉后列表变了，启动器随刷新同步。
        do { try store.clearLauncherChoices(); try controller.refresh() }
        catch { report(error.localizedDescription) }
    }
    func chooseLanguage(_ choice: AppLanguage?) {
        guard choice != languageChoice else { return }
        beginOperation()
        do { try languagePreferences.setChoice(choice) }
        catch { report(error.localizedDescription); return }
        languageChoice = choice
        // 选择框还在更新界面；而且确认后要退出，不能在 Swift 任务里进嵌套的 run loop。
        RunLoop.main.perform { [weak self] in MainActor.assumeIsolated { self?.confirmReopen() } }
    }
    func confirmReopen() {
        let alert = NSAlert()
        alert.messageText = L("重新打开 Multi-run？", "Reopen Multi-run?")
        alert.informativeText = L("换语言要重新打开后才生效。分身不会退出。", "The new language takes effect after you reopen Multi-run. Your profiles keep running.")
        alert.addButton(withTitle: L("重新打开", "Reopen"))
        alert.addButton(withTitle: L("以后", "Later"))
        if present(alert) == .alertFirstButtonReturn { reopen() }
    }
    private func reopen() {
        do { try reopener.schedule() }
        catch { report(L("无法重新打开 Multi-run：", "Couldn’t reopen Multi-run: ") + error.localizedDescription); return }
        reopening = true
        quitApplication {
            if onQuitApplication?() ?? false { return true }
            reopening = false
            reopener.cancel()
            return false
        }
    }
    func isCollapsed(_ section: PanelSection) -> Bool { settings.collapsedSections.contains(section) }
    func toggleSection(_ section: PanelSection) {
        settingsChanged { if !$0.collapsedSections.insert(section).inserted { $0.collapsedSections.remove(section) } }
    }
    func setLoginAtLaunch(_ enabled: Bool) {
        beginOperation()
        do { try loginItem.setEnabled(enabled); settingsChanged { $0.launchAtLogin = loginAtLaunch } }
        catch { report(error.localizedDescription) }
        objectWillChange.send()
    }
    func applySettings(_ value: AppSettings) {
        guard hasUsableSettings else { return }
        let previous = appliedSettings
        appliedSettings = value
        controller.automaticActionsEnabled = true
        controller.reopenAfterClientUpdate = value.reopenAfterClientUpdate
        relay?.isPaused = false
        relay?.setEnabled(value.loginInOwnWindow)
        if previous?.launcherApps != value.launcherApps {
            synchronizeLaunchers(settings: value, userInitiated: userOperation)
        }
        updater.updatePreferences(value.updatePreferences)
        if started && previous == nil { updater.startMonitoring() }
    }
}
