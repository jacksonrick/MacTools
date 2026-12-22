#!/bin/zsh
# 构建脚本
#
# 需要完整 Xcode（不只是 CommandLineTools）：Swift 宏插件（@Observable）与 macOS SDK
# 都由 Xcode 提供。若 xcode-select 指向 CommandLineTools，这里会自动优先用 Xcode.app。
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-Debug}"
shift || true  # 其余参数原样透传给 xcodebuild，例如 MARKETING_VERSION=1.0.0 CURRENT_PROJECT_VERSION=42

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

# `-Xfrontend -disable-sandbox` 关掉编译器插件沙箱：在禁止 sandbox-exec 的环境里
# （部分受管机器 / CI），SPM 清单编译与 @Observable 宏插件无法在沙箱内运行。
# 普通桌面环境留着无害；想恢复编译期沙箱可设 MACTOOLS_COMPILER_SANDBOX=1。
#
# 必须带 `$(inherited)`，**不能**只写 `OTHER_SWIFT_FLAGS=-Xfrontend -disable-sandbox`：
# 命令行上的 build setting 会整体覆盖每个目标自己的 `OTHER_SWIFT_FLAGS`，把 SPM 包在
# `Package.swift` 里声明的 `-enable-experimental-feature Lifetimes` 一起冲掉 ——
# 表现是 swift-nio 编不过（"@_lifetime attribute is only valid when experimental
# feature Lifetimes is enabled"），而且只在依赖需要重新编译（增量缓存失效 / 新增包）时炸。
SWIFT_FLAGS=()
if [[ "${MACTOOLS_COMPILER_SANDBOX:-0}" != "1" ]]; then
  SWIFT_FLAGS+=("OTHER_SWIFT_FLAGS=\$(inherited) -Xfrontend -disable-sandbox")
fi

xcodebuild \
  -project MacTools.xcodeproj \
  -scheme MacTools \
  -configuration "$CONFIG" \
  -derivedDataPath ./build \
  "${SWIFT_FLAGS[@]}" \
  "$@" \
  build
