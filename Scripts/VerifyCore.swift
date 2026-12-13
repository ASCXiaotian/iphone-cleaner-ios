// 在固定的 Linux 工具链上运行。SwiftSyntax 只用于 CI，不链接进 CleanerCore。
import Foundation
import SwiftParser
import SwiftSyntax

final class ImportCheck: SyntaxVisitor {
    var violations: [String] = []

    override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
        let path = node.path.map { $0.name.text }
        // 允许 import Foundation 和 import struct Foundation.Date 等单个符号导入。
        let expectedCount = node.importKindSpecifier == nil ? 1 : 2
        if path.first != "Foundation" || path.count != expectedCount {
            violations.append(node.trimmedDescription)
        }
        return .skipChildren
    }
}

func violations(_ source: String) -> [String] {
    let tree = Parser.parse(source: source)
    if tree.hasError { return ["无法解析 Swift 源码"] }
    let visitor = ImportCheck(viewMode: .sourceAccurate)
    visitor.walk(tree)
    return visitor.violations
}

struct Report: Decodable {
    struct Dataset: Decodable { let files: [File] }
    struct File: Decodable {
        struct Summary: Decodable { let lines: Lines }
        let filename: String
        let summary: Summary
    }
    struct Lines: Decodable {
        let count: Int
        let covered: Int
    }
    let data: [Dataset]
}

// 每个生产文件须恰好出现一次。以整数计数为准，绝不比较格式化百分比。
func checkedTotal(_ rows: [(String, Report.Lines)], sources: Set<String>) -> Int? {
    var remaining = sources
    var total = 0
    for (path, lines) in rows where sources.contains(path) {
        guard remaining.remove(path) != nil, lines.count >= 0, lines.covered == lines.count else {
            return nil
        }
        total += lines.count
    }
    return remaining.isEmpty && total > 0 ? total : nil
}

func selfTest() {
    let allowed = """
        // import UIKit
        let note = "import Photos"
        import Foundation
        import struct Foundation.Date
        """
    precondition(violations(allowed).isEmpty)
    let denied = [
        "   import UIKit", "import struct SwiftUI.Color", "@_exported import Photos",
        "#if os(iOS)\n  @preconcurrency import Contacts\n#endif",
        "import Foundation; import /* comment */ XCTest", "import FoundationNetworking",
        "import\nSomeOtherModule", "import Swift"
    ]
    for source in denied {
        precondition(!violations(source).isEmpty, source)
    }

    let full = Report.Lines(count: 10_000, covered: 10_000)
    let missed = Report.Lines(count: 10_000, covered: 9_999)
    let empty = Report.Lines(count: 0, covered: 0)
    let sources: Set<String> = ["A", "B"]
    precondition(checkedTotal([("A", full), ("B", full), ("Tests", missed)], sources: sources) == 20_000)
    for rows in [[], [("A", full)], [("A", full), ("B", missed)],
                 [("A", empty), ("B", empty)], [("A", full), ("A", full), ("B", full)]] {
        precondition(checkedTotal(rows, sources: sources) == nil)
    }
    print("检查器自测通过：允许 Foundation，拒绝 \(denied.count) 类非法导入；拒绝空报告、缺文件、漏行、零分母和重复文件")
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let root = URL(fileURLWithPath: "Packages/CleanerCore/Sources/CleanerCore", isDirectory: true)
let sources = Set(try FileManager.default.subpathsOfDirectory(atPath: root.path)
    .filter { $0.hasSuffix(".swift") }
    .map { root.appendingPathComponent($0).standardizedFileURL.path })
guard !sources.isEmpty else { fail("缺少 CleanerCore 生产源码") }

if CommandLine.arguments.count == 1 {
    selfTest()
    for path in sources.sorted() {
        let issues = violations(try String(contentsOfFile: path, encoding: .utf8))
        if !issues.isEmpty { fail("\(path) 只允许导入 Foundation：\(issues)") }
    }
    print("CleanerCore 导入检查通过，已检查 \(sources.count) 个生产源码文件")
} else {
    let url = URL(fileURLWithPath: CommandLine.arguments[1])
    let report = try JSONDecoder().decode(Report.self, from: Data(contentsOf: url))
    let rows = report.data.flatMap(\.files).map { ($0.filename, $0.summary.lines) }
    for (path, lines) in rows where sources.contains(path) {
        print("\(path): \(lines.covered)/\(lines.count)")
    }
    guard let total = checkedTotal(rows, sources: sources) else {
        fail("生产行覆盖率不完整，请检查漏行、缺失或重复的文件及分母")
    }
    print("CleanerCore: \(total)/\(total) executable lines (100%), 0 missed")
}
