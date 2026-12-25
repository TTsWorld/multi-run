import AppKit

struct LaunchArguments: Equatable {
    var updateRestart = false
    var showWindow = false
    var languageRestart = false
    init(updateRestart: Bool = false, showWindow: Bool = false, languageRestart: Bool = false) {
        self.updateRestart = updateRestart; self.showWindow = showWindow; self.languageRestart = languageRestart
    }
    init?(_ arguments: [String]) {
        switch arguments {
        case []: break
        case ["--update-restart"]: updateRestart = true
        case ["--update-restart", "--show-window"]: updateRestart = true; showWindow = true
        case ["--language-restart"]: languageRestart = true
        default: return nil
        }
    }
}

enum LaunchWindow: Equatable {
    case hidden, front, behind

    static func initial(arguments: LaunchArguments, quiet: Bool, loginItem: Bool, openedByLink: Bool) -> LaunchWindow {
        if quiet { return .hidden }
        if arguments.updateRestart { return arguments.showWindow ? .behind : .hidden }
        if arguments.languageRestart { return .front }
        // 链接启动时由链接自己决定要不要显示窗口。
        return loginItem || openedByLink ? .hidden : .front
    }

    static func isLoginItem(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
}

enum NoticePresentation: Equatable {
    case none, activate, orderFront

    // 面板和窗口都看不到时才打开窗口；应用不在最前面时只排到前面，不抢键盘焦点。
    static func required(panelOpen: Bool, windowOnScreen: Bool, appActive: Bool) -> NoticePresentation {
        if panelOpen || windowOnScreen { return .none }
        return appActive ? .activate : .orderFront
    }
}
