import MultiRunCore
@testable import MultiRunApp

@MainActor
final class RecordingUpdatePresentation: UpdatePresenting {
    var isPresented = false
    let recorder: SystemCallRecorder
    init(recorder: SystemCallRecorder) { self.recorder = recorder }
    func show(_ outcome: UpdateOutcome) { recorder.record("update.prompt", [outcome.message]) }
}

