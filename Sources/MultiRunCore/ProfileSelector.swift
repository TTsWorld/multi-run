import Foundation

public enum ProfileSelector {
    // profiles 要按显示顺序给（ProfileStore.listed），序号就是它的下标。
    // exact 给移除、删除用：同一条命令执行两次时，开头匹配会落到名称相近的另一个配置上。
    public static func match(_ selector: String, in profiles: [Profile], exact: Bool = false, allowNumber: Bool = true) throws -> Profile {
        let query = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let isNumber = !query.isEmpty && query.allSatisfy { $0.isASCII && $0.isNumber }
        var candidates = profiles.filter { $0.qualifiedName.caseInsensitiveCompare(query) == .orderedSame }
        if candidates.isEmpty { candidates = profiles.filter { $0.name.caseInsensitiveCompare(query) == .orderedSame } }
        if candidates.isEmpty, isNumber {
            // 只有不经确认的删除不认序号：删掉一个后序号前移，同一条命令会删到下一个。
            guard allowNumber else { throw MultiRunError(L("带 --yes 时不能用序号“\(query)”，因为删除后序号会变。请改写名称或完整 ID，可用 multirun list 查看。", "With --yes you can’t use the number “\(query)”, because numbers change after deleting. Use the name or full ID; run multirun list to see them.")) }
            if let number = Int(query), number > 0, number <= profiles.count { candidates = [profiles[number - 1]] }
        }
        // 纯数字不比 ID 开头，否则超出范围的序号会选中毫不相干的配置。
        if candidates.isEmpty { candidates = Self.candidates(query, in: profiles, idPrefix: !isNumber, exact: exact, name: \.name) }
        let choices = { (list: [Profile]) in list.map { "\($0.qualifiedName) (\($0.id.uuidString))" }.joined(separator: L("、", ", ")) }
        guard !candidates.isEmpty else {
            let forms = allowNumber ? L("完整名称、序号或完整 ID", "the full name, number, or full ID") : L("完整名称或完整 ID", "the full name or full ID")
            let near = !exact ? [] : profiles.filter { starts($0.name, with: query) || query.contains("/") && starts($0.qualifiedName, with: query) }
            if !near.isEmpty { throw MultiRunError(L("“\(query)”不是完整名称。这个命令要写\(forms)，名称开头相近的有：\(choices(near))。", "“\(query)” isn’t a full name. This command needs \(forms). Names that start like it: \(choices(near)).")) }
            if isNumber { throw MultiRunError(L("没有序号 \(query)，现在的序号是 1 到 \(profiles.count)。", "There’s no number \(query). Numbers currently run from 1 to \(profiles.count).")) }
            if exact { throw MultiRunError(L("没有找到分身“\(query)”。这个命令要写\(forms)，请用 multirun list 查看。", "No profile named “\(query)”. This command needs \(forms). Run multirun list to see them.")) }
            throw MultiRunError(L("没有找到分身“\(query)”，请用 multirun list 查看名称或 ID。", "No profile named “\(query)”. Run multirun list to see names and IDs."))
        }
        guard candidates.count == 1 else {
            throw MultiRunError(L("分身“\(query)”有歧义，请指定全名或\(exact ? "完整" : "更长的") ID：\(choices(candidates))。",
                                  "More than one profile matches “\(query)”. Use the full name or \(exact ? "the full" : "a longer") ID: \(choices(candidates))."))
        }
        return candidates[0]
    }
    public static func candidates<T: Identifiable>(_ selector: String, in items: [T], idPrefix: Bool = true, exact: Bool = false,
                                                   name: (T) -> String) -> [T] where T.ID == UUID {
        let query = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let named = items.filter { name($0).caseInsensitiveCompare(query) == .orderedSame }
        if !named.isEmpty { return named }
        if exact { return items.filter { $0.id.uuidString.caseInsensitiveCompare(query) == .orderedSame } }
        let prefixed = items.filter { starts(name($0), with: query) }
        if !prefixed.isEmpty || !idPrefix { return prefixed }
        return items.filter { $0.id.uuidString.lowercased().hasPrefix(query.lowercased()) }
    }
    public static func starts(_ name: String, with query: String) -> Bool {
        name.range(of: query, options: [.anchored, .caseInsensitive]) != nil
    }
}
