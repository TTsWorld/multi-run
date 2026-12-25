import Darwin
import XCTest
@testable import MultiRunCore

final class InstanceMatcherTests: XCTestCase {
    func testEqualsSeparatedUnknownAndMalformedDirectoryArguments() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        let data = store.directories(for: p).data!.path
        for args in [["fake", "--user-data-dir=\(data)"], ["fake", "--user-data-dir", data]] {
            let result = match(f, profiles: [p], args: args)
            XCTAssertEqual(result.assignments.values.first, p.id)
        }
        for args in [["fake", "--user-data-dir=/unknown"], ["fake", "--user-data-dir"], ["fake", "--user-data-dir="],
                     ["fake", "--user-data-dir", "--other"], ["fake", "--user-data-dir=relative"],
                     ["fake", "--user-data-dir=\(data)", "--user-data-dir=\(data)"]] {
            let result = match(f, profiles: [.system(.claude), p], args: args)
            XCTAssertTrue(result.assignments.isEmpty)
        }
    }

    func testOtherLaunchersBareCopiesAreDefaultButOurCopiesAreCorrectionCandidates() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作"), system = Profile.system(.claude)
        let foreign = f.root.appendingPathComponent("MultiClaude/Runtimes.noindex/\(UUID().uuidString)/Claude.app")
        XCTAssertEqual(match(f, profiles: [system, p], args: ["fake"], bundleURL: foreign).assignments.values.first, system.id)
        let own = f.paths.runtimes.appendingPathComponent("\(p.id.uuidString)/Claude 工作.app")
        let result = match(f, profiles: [system, p], args: ["fake"], bundleURL: own)
        XCTAssertTrue(result.assignments.isEmpty)
        XCTAssertEqual(result.bareCopies.values.first, p.id)
        let unknown = f.paths.runtimes.appendingPathComponent("\(UUID().uuidString)/Unknown.app")
        XCTAssertTrue(match(f, profiles: [system, p], args: ["fake"], bundleURL: unknown).assignments.isEmpty)
    }

    func testUnreadableArgumentsRetainOnlySamePIDAndStartTime() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        let identity = ProcessIdentity(pid: 123, startedAt: Date(timeIntervalSince1970: 1))
        let previous = [identity: p.id]
        let same = ApplicationProcess(pid: 123, startedAt: identity.startedAt, bundleIdentifier: ClientSpec(.claude).bundleIdentifier)
        let reused = ApplicationProcess(pid: 123, startedAt: Date(timeIntervalSince1970: 2), bundleIdentifier: ClientSpec(.claude).bundleIdentifier)
        let unknownStart = ApplicationProcess(pid: 123, startedAt: nil, bundleIdentifier: ClientSpec(.claude).bundleIdentifier)
        for (process, keep) in [(same, true), (reused, false), (unknownStart, false)] {
            let result = InstanceMatcher.match(processes: [process], profiles: [p], store: store, bundleIdentifiers: [.claude: ClientSpec(.claude).bundleIdentifier], previous: previous)
            XCTAssertEqual(result.assignments[process.identity] == p.id, keep)
        }
    }

    func testDifferentBundleAndTerminatedProcessesAreIgnored() throws {
        let f = try Fixture()
        for process in [ApplicationProcess(pid: 1, startedAt: Date(), bundleIdentifier: "other", arguments: []),
                        ApplicationProcess(pid: 2, startedAt: Date(), bundleIdentifier: ClientSpec(.claude).bundleIdentifier, arguments: [], isTerminated: true)] {
            XCTAssertTrue(InstanceMatcher.match(processes: [process], profiles: [.system(.claude)], store: f.store,
                                                bundleIdentifiers: [.claude: ClientSpec(.claude).bundleIdentifier]).assignments.isEmpty)
        }
    }

    private func match(_ f: Fixture, profiles: [Profile], args: [String]?, bundleURL: URL? = nil) -> InstanceMatcher.Result {
        let process = ApplicationProcess(pid: 42, startedAt: Date(), bundleIdentifier: ClientSpec(.claude).bundleIdentifier, bundleURL: bundleURL, arguments: args)
        return InstanceMatcher.match(processes: [process], profiles: profiles, store: f.store, bundleIdentifiers: [.claude: ClientSpec(.claude).bundleIdentifier])
    }


    func testPathIdentityAcceptsSymlinksCaseAndNormalizedMissingPaths() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作"), data = store.directories(for: p).data!
        let alias = f.root.appendingPathComponent("alias")
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: data)
        XCTAssertEqual(match(f, profiles: [p], args: ["fake", "--user-data-dir=\(alias.path)"]).assignments.values.first, p.id)
        let mixedCase = data.deletingLastPathComponent().appendingPathComponent("DATA")
        if f.fm.fileExists(atPath: mixedCase.path) {
            XCTAssertEqual(match(f, profiles: [p], args: ["fake", "--user-data-dir=\(mixedCase.path)"]).assignments.values.first, p.id)
        } else {
            XCTAssertFalse(FileSafety.samePath(data, mixedCase))
        }
        let missing = data.appendingPathComponent("missing")
        XCTAssertTrue(FileSafety.samePath(missing, data.appendingPathComponent("other/../missing")))
    }
}
