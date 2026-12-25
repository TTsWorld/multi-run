import AppKit
import MultiRunCore
@testable import MultiRunApp

@MainActor
final class RecordingDialogs: DialogSystem {
    let recorder: SystemCallRecorder
    var response = NSApplication.ModalResponse.cancel
    var inspect: ((NSAlert) -> Void)?
    init(recorder: SystemCallRecorder) { self.recorder = recorder }
    func activate() { recorder.record("dialog.activate") }
    var windows: [NSWindow?] = []
    func runModal(_ alert: NSAlert, on window: NSWindow?) -> NSApplication.ModalResponse {
        windows.append(window)
        recorder.record("dialog.present", [alert.messageText])
        inspect?(alert)
        return response
    }
}

