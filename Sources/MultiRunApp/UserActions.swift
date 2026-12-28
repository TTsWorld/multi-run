import AppKit
import MultiRunCore

@MainActor
protocol UserActions: AnyObject {
    func reveal(_ url: URL)
    func open(_ url: URL) -> Bool
}

@MainActor
final class SystemUserActions: UserActions {
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }
}

@MainActor
final class RecordingUserActions: UserActions {
    private let recorder: SystemCallRecorder
    init(recorder: SystemCallRecorder) { self.recorder = recorder }
    func reveal(_ url: URL) { recorder.record("workspace.reveal", [url.path]) }
    func open(_ url: URL) -> Bool { recorder.record("workspace.open", [url.isFileURL ? url.path : Log.redact(url)]); return true }
}
