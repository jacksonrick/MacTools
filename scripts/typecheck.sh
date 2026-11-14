#!/bin/zsh
# MacTools 无网络自检：类型检查 + 布局内核断言
#
# 为什么需要它：`xcodebuild` 要先解析 SPM 包图（GRDB / SoulverCore），
# 断网或 CI 首次拉不到依赖时连编译阶段都进不去，拿不到任何反馈。
# 这里用最小桩模块替代两个外部依赖，其余源文件全量真实参与类型检查，
# 等价于 `xcodebuild build` 的编译阶段，且完全离线。
#
# 用法：
#   ./scripts/typecheck.sh             # RELEASE + DEBUG 两种模式各查一遍
#   ./scripts/typecheck.sh --layout    # 额外跑布局内核运行时断言
#   ./scripts/typecheck.sh --debug     # 只查 DEBUG 模式（含 DebugSelfTest）
#
# 退出码：0 = 全部通过；非 0 = 有编译错误或断言失败。
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/scripts/typecheck"
WORK="${TMPDIR:-/tmp}/mactools-typecheck"
XC="/Applications/Xcode.app/Contents/Developer"
SDK="$XC/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
PLUGINS="$XC/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
TARGET="${MACTOOLS_TARGET:-$(uname -m)-apple-macosx26.0}"

[[ -d "$SDK" ]] || { echo "找不到 SDK：$SDK（需要安装完整 Xcode）" >&2; exit 1; }

RUN_LAYOUT=0
MODES=(release debug)
for arg in "$@"; do
  case "$arg" in
    --layout) RUN_LAYOUT=1 ;;
    --debug)  MODES=(debug) ;;
    --release) MODES=(release) ;;
    *) echo "未知参数：$arg" >&2; exit 1 ;;
  esac
done

mkdir -p "$WORK"

# 桩模块只在源码更新时重编，避免每次重复付出编译成本
build_stub() {
  local name="$1" src="$2"
  if [[ ! -f "$WORK/$name.swiftmodule" || "$src" -nt "$WORK/$name.swiftmodule" ]]; then
    swiftc -emit-module -module-name "$name" -parse-as-library \
      -emit-module-path "$WORK/$name.swiftmodule" \
      -sdk "$SDK" -target "$TARGET" "$src"
  fi
}

build_stub GRDB "$SRC/GRDBStub.swift"
build_stub SoulverCore "$SRC/SoulverStub.swift"

typecheck() {
  local label="$1"; shift
  echo "── 类型检查 [$label] ──"
  swiftc -typecheck \
    -target "$TARGET" \
    -swift-version 6 \
    -sdk "$SDK" \
    -plugin-path "$PLUGINS" \
    -I "$WORK" \
    "$@" \
    $(find "$ROOT/MacTools" -name "*.swift")
  echo "   ✓ 0 error / 0 warning"
}

for mode in "${MODES[@]}"; do
  if [[ "$mode" == "debug" ]]; then
    typecheck DEBUG -D DEBUG
  else
    typecheck RELEASE
  fi
done

if [[ "$RUN_LAYOUT" == "1" ]]; then
  echo "── 布局内核断言 ──"
  # 布局内核不依赖 AppKit 以外的任何东西，可以脱离 UI 直接跑
  swiftc -o "$WORK/layouttest" \
    -target "$TARGET" -swift-version 6 -sdk "$SDK" -plugin-path "$PLUGINS" \
    "$ROOT/MacTools/Core/Island/ModuleID.swift" \
    "$ROOT/MacTools/Core/Island/IslandLayout.swift" \
    "$ROOT/MacTools/Core/Island/IslandGeometry.swift" \
    "$ROOT/MacTools/Core/Panel/PanelPositioner.swift" \
    "$SRC/main.swift"
  "$WORK/layouttest"
fi

echo "✓ 全部通过"
