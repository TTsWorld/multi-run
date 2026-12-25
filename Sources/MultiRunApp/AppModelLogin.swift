import MultiRunCore

extension AppModel {
    func login(_ profile: Profile) {
        beginOperation()
        guard hasUsableSettings else { report(L("设置无法读取，登录辅助已暂停。请修复设置后重试。", "Sign-in assistance is paused because settings can’t be read. Fix the settings file and try again.")); return }
        accountTask { try await self.signIn.start(profile) }
    }
}
