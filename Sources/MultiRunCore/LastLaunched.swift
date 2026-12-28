import Foundation
import Darwin

// 每个分身上次启动的时间，单独存一个小文件，和分身列表用同一把锁。
extension ProfileStore {
    // 没有或损坏都当作没有记录。
    public func lastLaunched() -> [UUID: Date] {
        guard FileSafety.info(paths.lastLaunched).map({ $0.st_mode & S_IFMT == S_IFREG }) == true,
              let data = try? Data(contentsOf: paths.lastLaunched),
              let stored = try? JSONDecoder().decode([String: Date].self, from: data) else { return [:] }
        return stored.reduce(into: [:]) { result, item in
            if let id = UUID(uuidString: item.key) { result[id] = item.value }
        }
    }

    // 只记列表里还有的分身，时间比记录新的才写；返回写完后的记录。
    func recordLaunches(_ times: [UUID: Date]) throws -> [UUID: Date] {
        try withLoadedCatalog { catalog in
            var records = lastLaunched(), changed = false
            for (id, date) in times where catalog.profiles.contains(where: { $0.id == id }) && date > records[id] ?? .distantPast {
                records[id] = date; changed = true
            }
            if changed { try saveLaunches(records) }
            return records
        }
    }

    // 调用方已经持有列表锁。分身已经移除了，清理失败不能让移除报错。
    func forgetLaunch(_ id: UUID) {
        var records = lastLaunched()
        guard records.removeValue(forKey: id) != nil else { return }
        do { try saveLaunches(records) }
        catch { Log.write(L("无法清理上次启动的记录：", "Couldn’t clear the last launch record: ") + error.localizedDescription) }
    }

    private func saveLaunches(_ records: [UUID: Date]) throws {
        let stored = Dictionary(uniqueKeysWithValues: records.map { ($0.key.uuidString, $0.value) })
        try FileSafety.atomicWrite(JSONEncoder().encode(stored), to: paths.lastLaunched)
    }
}
