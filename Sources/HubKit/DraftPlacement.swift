import Foundation

/// Which pending line comments GitHub can pin to the diff.
///
/// A comment must name a file the pull request changes and a line inside one
/// of its hunks; otherwise GitHub rejects the whole review with
/// "Path could not be resolved" or "Line could not be resolved".
public enum DraftPlacement {
    public static func place(_ drafts: [DraftComment], in files: [PRFile]) -> (placed: [DraftComment], loose: [DraftComment]) {
        var placed: [DraftComment] = [], loose: [DraftComment] = []
        for draft in drafts {
            guard let file = file(for: draft.path, in: files) else { loose.append(draft); continue }
            var fixed = draft
            fixed.path = file.filename
            // No patch (binary or very large file): GitHub has the final word.
            if let patch = file.patch, !lines(in: patch, side: draft.side).contains(draft.line) {
                loose.append(draft)
            } else {
                placed.append(fixed)
            }
        }
        return (placed, loose)
    }

    /// The changed file a path means: an exact match, or the one file it is a
    /// clear prefix-trimmed or prefix-added variant of ("./x", "a/x", "repo/x").
    static func file(for path: String, in files: [PRFile]) -> PRFile? {
        if let exact = files.first(where: { $0.filename == path }) { return exact }
        var trimmed = path
        while trimmed.hasPrefix("./") { trimmed.removeFirst(2) }
        if let exact = files.first(where: { $0.filename == trimmed }) { return exact }
        let near = files.filter { trimmed.hasSuffix("/" + $0.filename) || $0.filename.hasSuffix("/" + trimmed) }
        return near.count == 1 ? near[0] : nil
    }

    /// Line numbers a comment may use on one side of a unified-diff patch.
    static func lines(in patch: String, side: DiffSide) -> Set<Int> {
        var result = Set<Int>()
        var old = 0, new = 0
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("@@") {
                let numbers = line.split(separator: " ")
                func start(_ marker: Character) -> Int {
                    guard let part = numbers.first(where: { $0.first == marker }) else { return 0 }
                    return Int(part.dropFirst().split(separator: ",")[0]) ?? 0
                }
                old = start("-"); new = start("+")
                continue
            }
            switch line.first {
            case "+": if side == .right { result.insert(new) }; new += 1
            case "-": if side == .left { result.insert(old) }; old += 1
            case "\\": break // "\ No newline at end of file"
            default:
                result.insert(side == .right ? new : old)
                old += 1; new += 1
            }
        }
        return result
    }
}
