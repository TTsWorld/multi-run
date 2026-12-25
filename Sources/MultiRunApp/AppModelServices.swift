import Foundation
import Combine
import MultiRunCore

extension AppModel {
    func connectServices() {
        updater.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observations)
        signIn.onFinish = { [weak self] in self?.updater.relaunchConditionsChanged() }
        updater.$outcome.compactMap { $0 }.sink { [weak self] value in
            guard let self, !self.checkingUpdate else { return }
            self.updateResult = value
            if case .available = value { self.onClosePanel?(); self.updatePrompt.show(value) }
        }.store(in: &observations)
        updater.onPreferencesChange = { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, !self.terminating else { return }
                let checked = self.settings.nextUpdateCheck != value.nextCheck
                self.saveServiceSettings {
                    $0.updateMode = value.mode; $0.skippedUpdateVersion = value.skippedVersion; $0.nextUpdateCheck = value.nextCheck
                    if checked { $0.lastUpdateCheck = Date() }
                }
            }
        }
        updater.relaunchContext = { [weak self] in
            guard let self else { return UpdateRelaunchContext(interfaceInUse: true, signingIn: false) }
            let window = self.windowStatus()
            return UpdateRelaunchContext(interfaceInUse: self.panelOpen || self.activation != nil || window.open && window.active || !self.ready || self.terminating,
                                         signingIn: self.signIn.isActive,
                                         accountOperation: self.accountOperations > 0 || self.controller.states.values.contains(where: { $0 == .starting || $0 == .stopping }),
                                         presentingDialog: self.presentingDialogs > 0 || self.sheet != nil || self.checkingUpdate || self.updatePrompt.isPresented,
                                         windowOpen: window.open)
        }
        updater.terminateForRelaunch = { [weak self] in self?.onTerminateForUpdate?() }
    }

    func showWindow() {
        // 激活不是立即生效的，这段时间也算在使用界面，否则面板一收起就会为更新而重启。
        if !windowStatus().active {
            activation?.cancel()
            let timeout = activationTimeout
            activation = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                if !Task.isCancelled { self?.activationEnded() }
            }
        }
        onShowWindow?()
    }
    func activationEnded() {
        activation?.cancel(); activation = nil
        recheckRelaunch()
    }
    // 先显示窗口再收起面板。
    func openWindow(closingPanel close: () -> Void) {
        showWindow()
        close()
    }

    // 调用处可能正在更新界面状态，等它做完再判断能不能重启。
    func recheckRelaunch() {
        Task { [weak self] in self?.updater.relaunchConditionsChanged() }
    }

    // isRestart：应用自己为更新或换语言重开的，不再打开"随 Multi-run 打开"的分身。
    func start(isRestart: Bool = false) {
        guard !started, !terminating else { return }
        started = true
        if !hasUsableSettings { relay?.check() }
        applySettings(settings)
        controller.startMonitoring()
        if hasUsableSettings {
            controller.openAtLaunch(isRestart: isRestart)
            relay?.applicationDidStart()
            updater.startMonitoring()
        }
        ready = true
        confirmStartup()
    }

    func confirmStartup() {
        guard launchConfirmation == nil else { return }
        let updates = updates
        launchConfirmation = Task { [weak self] in
            do { try await updates.confirmLaunch() }
            catch {
                guard !Task.isCancelled else { return }
                self?.report(L("更新启动确认失败：", "Couldn’t confirm that the update launched: ") + error.localizedDescription, userInitiated: false)
            }
        }
    }

    func setPanelOpen(_ value: Bool) {
        panelOpen = value
        if !value { updater.relaunchConditionsChanged() }
    }
    func requestUpdateTermination(_ terminate: @escaping () -> Bool) {
        // 从 Swift 任务退出后再交给 AppKit，嵌套 run loop 才能运行准备退出的主线程任务。
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.terminating else { return }
                if !terminate() {
                    do { try self.updater.cancelRelaunch() }
                    catch { self.report(L("无法取消更新重启：", "Couldn’t cancel the update restart: ") + error.localizedDescription) }
                }
            }
        }
    }
    func beginTermination() { terminating = true; ready = false }
    func quitApplication(_ terminate: () -> Bool) {
        let previous = (terminating, ready)
        beginTermination()
        onClosePanel?()
        if !terminate() { (terminating, ready) = previous }
    }
    func prepareForTermination(isUpdateRestart: Bool = false, timeout: TimeInterval = 8) async {
        beginTermination()
        do { try updates.confirmLaunchIfAvailable(); launchConfirmation?.cancel() }
        catch FileLockFailure.busy { confirmStartup() }
        catch { Log.write(L("退出时未能确认更新启动：", "Couldn’t confirm the update launch while quitting: ") + error.localizedDescription) }
        signIn.finish(); updater.stopMonitoring()
        controller.stopMonitoring()
        do { try accountLaunchers.prepareForTermination() } catch { Log.write(error.localizedDescription) }
        if !isUpdateRestart {
            do { try updater.finishForTermination() } catch { Log.write(L("退出时未能完成更新：", "Couldn’t finish the update while quitting: ") + error.localizedDescription) }
        }
        let quitClients = settings.quitClientsOnExit && !reopening
        var finished = false
        let cleanup = Task { @MainActor [self] in
            defer { finished = true }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in await self.relay?.prepareForTermination() }
                group.addTask { @MainActor in await self.controller.prepareForTermination(quitClients: quitClients, isUpdateRestart: isUpdateRestart) }
            }
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        while !finished && ContinuousClock.now < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        if !finished { cleanup.cancel(); Log.write(L("退出清理达到时限", "Cleanup on quit hit the time limit")) }
    }
}
