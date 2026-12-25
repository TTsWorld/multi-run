import MultiRunCore

extension AppModel {
    func showImports() {
        scanImports()
        sheet = .imports
    }
    func scanImports() {
        beginOperation()
        candidates = []; importedCandidates = []; importError = nil
        do { candidates = ImportScanner(paths: store.paths).scan(existing: try store.load(), store: store) }
        catch { importError = error.localizedDescription }
    }
    func importCandidate(_ candidate: ImportCandidate) {
        guard !importedCandidates.contains(candidate.id) else { return }
        beginOperation()
        importError = nil
        do {
            if let recovered = candidate.recoveredProfile { _ = try store.recover(recovered) }
            else { _ = try store.importProfile(client: candidate.client, name: candidate.name, data: candidate.data, home: candidate.home) }
            importedCandidates.insert(candidate.id)
            try controller.refresh()
            relay?.profilesDidChange()
        } catch { importError = error.localizedDescription }
    }
}
