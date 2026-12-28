import AppKit
import SwiftUI

// SwiftUI 的弹窗默认让系统拒绝退出和注销，连 applicationShouldTerminate 都不调用。
struct QuitWhilePresented: NSViewRepresentable {
    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}
}
