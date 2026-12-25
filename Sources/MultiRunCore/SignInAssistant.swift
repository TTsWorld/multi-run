import Foundation
import Combine

@MainActor
public final class SignInAssistant: ObservableObject {
    @Published public private(set) var notice: String?
    @Published public private(set) var isActive = false
    public var onFinish: (() -> Void)?
    private let controller: InstanceController
    private let store: ProfileStore
    private let relay: LinkRelay?
    private let port: LoginPort
    private let now: () -> Date
    private var token: UUID?
    private var identity: ProcessIdentity?
    private var log: SignInLog?
    private var deadline: Date?
    private var timer: Timer?
    private var opening: Task<Void, Never>?
    private var name = ""

    public init(controller: InstanceController, store: ProfileStore, relay: LinkRelay?, port: LoginPort? = nil, now: @escaping () -> Date = Date.init) {
        self.controller = controller; self.store = store; self.relay = relay; self.now = now
        self.port = port ?? LoginPort(system: store.paths.isIsolated
            ? RecordingLoginPortSystem(recorder: SystemCallRecorder(file: store.paths.systemCalls)) : SocketLoginPortSystem())
    }
    deinit { timer?.invalidate(); opening?.cancel() }
    public func start(_ profile: Profile) async throws {
        let token = try begin(profile)
        try await open(profile, token: token)
    }
    public func accept(_ profile: Profile, onFailure: @escaping (String) -> Void) throws -> String {
        let token = try begin(profile)
        opening = Task { [weak self] in
            guard let self else { return }
            do { try await self.open(profile, token: token) }
            catch { onFailure(error.localizedDescription) }
        }
        return L("已受理“\(profile.name)”的登录请求，请在客户端窗口里登录；可在 Multi-run 提示行点“完成”结束登录辅助。", "Use the client window to sign in to “\(profile.name)”. To end sign-in assistance, click Done in Multi-run’s message.")
    }
    private func begin(_ profile: Profile) throws -> UUID {
        guard !isActive else { throw MultiRunError(L("已有一个分身正在登录，请先完成或点“完成”结束，再登录下一个。", "Another profile is signing in. Finish it, or click Done, before signing in to the next one.")) }
        try store.validateForLaunch(profile)
        if profile.client == .codex {
            guard try port.isAvailable() else { throw MultiRunError(L("另一个 Codex 分身正在登录，请先完成它，本次没有打开新窗口。", "Another Codex profile is signing in. Finish it first. No new window was opened.")) }
        } else { log = try SignInLog(file: store.paths.userHome.appendingPathComponent("Library/Logs/Claude/main.log")) }
        let token = UUID(); self.token = token
        name = profile.name
        isActive = true
        notice = L("正在打开“\(profile.name)”的登录窗口…", "Opening the sign-in window for “\(profile.name)”…")
        deadline = now().addingTimeInterval(600)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.poll() } }
        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
        return token
    }
    private func open(_ profile: Profile, token: UUID) async throws {
        do {
            _ = try await controller.open(profile)
            guard self.token == token else { return }
            guard let process = controller.processIdentity(for: profile), process.startedAt != nil else { throw MultiRunError(L("无法确认登录窗口的进程，请稍后重试。", "Can’t confirm the sign-in window’s process. Try again in a moment.")) }
            identity = process
            if profile.client == .claude {
                relay?.preferredTarget = process
                notice = relay?.multiClaudeIsRunning == true
                    ? L("MultiClaude 正在处理登录链接，请让“\(profile.name)”的窗口保持在最前面。", "MultiClaude is handling sign-in links. Keep the “\(profile.name)” window in front.")
                    : L("请在“\(profile.name)”的 Claude 窗口里登录，完成后会自动结束登录辅助。", "Use the Claude window for “\(profile.name)” to sign in. Sign-in assistance ends automatically when you’re done.")
            } else { notice = L("请在这个窗口里登录，一次只登录一个 Codex 账号。", "Use this window to sign in, one Codex account at a time.") }
        } catch {
            guard self.token == token else { return }
            finish(); throw error
        }
    }
    public func poll() {
        guard isActive else { return }
        if let identity, !controller.isAlive(identity) { finish(); return }
        if let deadline, now() >= deadline { finish(); notice = L("登录辅助已在 10 分钟后结束；需要时请重新选择“登录…”。", "Sign-in assistance ended after 10 minutes. Choose “Sign In…” again if you need it."); return }
        do { if try log?.poll() == true { finish(); notice = L("“\(name)”登录完成。", "Signed in to “\(name)”.") } }
        catch { finish(); notice = L("无法继续读取 Claude 登录完成状态，请在客户端确认登录是否完成。", "Can’t tell whether Claude finished signing in. Check in the client.") }
    }
    public func finish() {
        token = nil
        opening?.cancel(); opening = nil
        timer?.invalidate(); timer = nil
        relay?.preferredTarget = nil
        identity = nil; log = nil; deadline = nil
        isActive = false; notice = nil
        onFinish?()
    }
    public func beginOperation() { if !isActive { notice = nil } }
}
