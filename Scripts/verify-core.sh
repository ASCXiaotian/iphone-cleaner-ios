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
grep -Eq 'Executed [1-9][0-9]* tests?, with 0 failures' "$work/test.log" || {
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
