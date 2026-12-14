#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift --version
llvm-cov --version
llvm-profdata --version

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
host="$(dirname "$(command -v swiftc)")/../lib/swift/host"
swiftc -I "$host" -L "$host" -Xlinker -rpath -Xlinker "$host" \
  Scripts/VerifyCore.swift -o "$work/verify"
"$work/verify"

# 6.4.3 的 Swift Build 在部分 Linux 环境发现了 0 个 XCTest。
# 固定经验证的 native 构建方式，使用独立目录防止沿用旧 profdata。
args=(--package-path Packages/CleanerCore --scratch-path "$work/build" --build-system native)
swift test "${args[@]}" --enable-code-coverage 2>&1 | tee "$work/test.log"
# 仅认最外层 All tests 通过行紧随的总汇，不接受子套件、零测试或跳过。
awk -v suite="Test Suite 'All tests' passed at " '
  index($0, suite) == 1 { summaries++; line = NR + 1; next }
  NR == line && /^[[:space:]]*Executed [1-9][0-9]* tests?, with 0 failures? \(0 unexpected\)/ { passed++ }
  END { exit !(summaries == 1 && passed == 1) }
' "$work/test.log" || {
  echo "未找到非零且通过的 XCTest 汇总" >&2
  exit 1
}
bin="$(swift build "${args[@]}" --show-bin-path)"
binary="$bin/CleanerCorePackageTests.xctest"
profile="$bin/codecov/default.profdata"
test -x "$binary"
test -s "$profile"
llvm-cov export -summary-only "$binary" -instr-profile="$profile" > "$work/coverage.json"
"$work/verify" "$work/coverage.json"

# Linux 只能解析 SwiftUI 语法。另编译不依赖 Apple SDK 的实际存档适配器。
swiftc -frontend -parse App/*.swift
swiftc -frontend -parse SMSFilter/*.swift
swiftc -emit-library -emit-module -module-name CleanerCore \
  Packages/CleanerCore/Sources/CleanerCore/*.swift \
  -emit-module-path "$work/CleanerCore.swiftmodule" -o "$work/libCleanerCore.so"
swiftc -parse-as-library -I "$work" -L "$work" -lCleanerCore -Xlinker -rpath -Xlinker "$work" \
  App/HistoryFile.swift App/MeasurementService.swift App/OnceRequest.swift App/ConversionFiles.swift \
  Scripts/VerifyMeasurements.swift \
  -o "$work/measurements"
"$work/measurements"

swiftc -parse-as-library -I "$work" -L "$work" -lCleanerCore -Xlinker -rpath -Xlinker "$work" \
  App/HistoryFile.swift App/MeasurementService.swift App/SMSInstallation.swift Scripts/VerifySMS.swift \
  -o "$work/sms"
"$work/sms"

# 仅使用自造临时文件。系统选择器和协调器用假实现，实际运行逐级检查、哈希读取和删除适配器。
swiftc -parse-as-library -I "$work" -L "$work" -lCleanerCore -Xlinker -rpath -Xlinker "$work" \
  App/HistoryFile.swift App/MeasurementService.swift App/FolderDescriptor.swift App/FolderReader.swift \
  App/FolderJob.swift App/BackupDirectory.swift App/ToolJournal.swift \
  Scripts/VerifyFolders.swift Scripts/VerifyToolStorage.swift -o "$work/folders"
"$work/folders"
