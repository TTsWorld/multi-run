import AppKit
import Combine
import MultiRunCore

extension AppModel {
    func handleControl(_ request: ManagerControlRequest) async -> ManagerControlReply {
        do {
            let result: String
            switch request.command {
            case .show:
                guard request.arguments.isEmpty else { throw MultiRunError(L("show 不接受参数。", "show takes no arguments.")) }
                Log.write(L("收到显示窗口的控制请求", "Received a control request to show the window"))
                showWindow(); result = ""
            case .update:
                result = try await controlUpdate(request.arguments)
            }
            return ManagerControlReply(request: request, result: result)
        } catch {
            report(error.localizedDescription)
            return ManagerControlReply(request: request, error: error.localizedDescription)
        }
    }

    func handle(_ url: URL) {
        if url.scheme?.lowercased() == "multirun" {
            let available: [Profile]
            do { available = url.host?.lowercased() == "open" ? try store.load() : profiles }
            catch { Log.write(L("分身列表无法读取，忽略链接：", "Can’t read the profile list; ignoring link: ") + Log.redact(url)); return }
            guard let operation = MultiRunLink.parse(url, profiles: available) else { Log.write(L("忽略链接：", "Ignoring link: ") + Log.redact(url)); return }
            beginOperation()
            switch operation {
            case .open(let id): if let profile = available.first(where: { $0.id == id }) { open(profile) }
            case .show: showWindow()
            }
            return
        }
        guard url.scheme?.lowercased() == "claude" else { return }
        beginOperation()
        guard let relay else { report(L("没有找到 Claude.app，请安装客户端后重新登录。", "Claude.app wasn’t found. Install the client and sign in again.")); return }
        Task { do { try await relay.handle(url, lastUsed: controller.lastClaude) } catch { report(error.localizedDescription) } }
    }}
