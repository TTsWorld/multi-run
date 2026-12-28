import Foundation
import MultiRunCore

@MainActor
protocol UpdatePresenting: AnyObject {
    var isPresented: Bool { get }
    func show(_ outcome: UpdateOutcome)
}

@MainActor
final class SystemUpdatePresentation: UpdatePresenting {
    let prompt: UpdatePrompt
    var isPresented: Bool { prompt.isPresented }
    init(updater: Updater, openDownloadPage: @escaping () -> Void) { prompt = UpdatePrompt(updater: updater, openDownloadPage: openDownloadPage) }
    func show(_ outcome: UpdateOutcome) { prompt.show(outcome) }
}

extension AppModel {
    func makeUpdatePrompt() -> any UpdatePresenting {
        SystemUpdatePresentation(updater: updater, openDownloadPage: { [weak self] in self?.openDownloadPage() })
    }
    // 设置页里的检查把结果写在页面上，只有发现新版本才弹窗；菜单里没有页面可写，总是弹窗。
    func checkForUpdates(inPage: Bool = false) {
        guard !checkingUpdate else { return }
        checkingUpdate = true
        updateResult = nil
        onClosePanel?()
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.updater.check(manual: true)
            self.updateResult = outcome
            var found = false
            if case .available = outcome { found = true }
            if found || !inPage { self.updatePrompt.show(outcome) }
            self.checkingUpdate = false
            self.recheckRelaunch()
        }
    }
    func controlUpdate(_ arguments: [String]) async throws -> String {
        guard arguments.isEmpty else { throw MultiRunError(L("update 不接受参数；检查更新请在命令行运行 multirun update --check。", "update takes no arguments. To check for updates, run multirun update --check in Terminal.")) }
        if !updater.hasKey { throw MultiRunError(await updater.check(manual: true).message) }
        guard !updater.busy else { throw MultiRunError(UpdateOutcome.busy.message) }
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.updater.check(manual: true, install: true)
            self.report(outcome.message, userInitiated: false)
            self.updater.relaunchConditionsChanged()
        }
        return L("已受理更新请求，请在 Multi-run 的提示或更新窗口中查看结果。", "Update request received. See the result in Multi-run’s message or update window.")
    }
}
