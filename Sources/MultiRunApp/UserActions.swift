import AppKit
import MultiRunCore

@MainActor
protocol UserActions: AnyObject {
    func reveal(_ url: URL)
    func open(_ url: URL) -> Bool
    func copy(_ text: String)
}

@MainActor
final class SystemUserActions: UserActions {
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }
    func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
}

@MainActor
final class RecordingUserActions: UserActions {
    private let recorder: SystemCallRecorder
    init(recorder: SystemCallRecorder) { self.recorder = recorder }
    func reveal(_ url: URL) { recorder.record("workspace.reveal", [url.path]) }
    func open(_ url: URL) -> Bool { recorder.record("workspace.open", [url.isFileURL ? url.path : Log.redact(url)]); return true }
    func copy(_ text: String) { recorder.record("clipboard.copy", [text]) }
}
