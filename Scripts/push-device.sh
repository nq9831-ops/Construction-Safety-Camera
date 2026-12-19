#!/usr/bin/env bash
# 真机推送防呆脚本：递增构建号 → 生成工程 → 用 -target 方式构建 iphoneos →
# 校验产物确实是新包 → 安装到真机（可选启动）。
#
# 用法：
#   Scripts/push-device.sh [--device <UDID>] [--launch] [--no-bump] [--build-only]
#
#   --device <UDID>  目标设备 UDID（默认 00008150-001E15A40133C01C，iPhone 17 Pro）
#   --launch         安装完成后自动启动 App（默认只安装、不启动——设备可能正在被使用）
#   --no-bump        不递增 project.yml 里的 CURRENT_PROJECT_VERSION
#   --build-only     只构建并校验产物，不安装、不启动（本地验证脚本用）
#
# 防呆点：
#   1. 工作区不干净（有未提交改动）直接退出，避免把半成品推上真机；
#   2. 必须用 `-target ConstructionSafetyCamera -sdk iphoneos` 构建：
#      用 `-scheme` 时可能静默跳过 App 目标，BUILD SUCCEEDED 但产物还是旧包；
#   3. 安装前核对：产物二进制时间戳晚于构建开始时间、包含关键符号、
#      Info.plist 的 CFBundleVersion 等于预期构建号——任何一项不符都中止安装；
#   4. 本机若启用了 Xcode 的包清单沙箱，xcodebuild 解析 SPM 依赖可能报沙箱错误。
#      一次性处理：`defaults write com.apple.dt.Xcode IDEPackageSupportDisableManifestSandbox -bool YES`
#      然后重启 Xcode；命令行构建这里再显式带上 OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'。
#   5. 安装前尽量用 devicectl 截屏留一份现场界面，便于确认设备是否正在被使用；
#      默认不自动启动 App（要启动显式加 --launch）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DEVICE="00008150-001E15A40133C01C"
DO_LAUNCH=0
DO_BUMP=1
BUILD_ONLY=0
BUNDLE_ID="com.nq9831.ConstructionSafetyCamera"
BUILD_DIR="$ROOT/.build-device"
SYMROOT="$BUILD_DIR/sym"
OBJROOT="$BUILD_DIR/obj"

usage() {
  sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --device)
      if [ $# -lt 2 ]; then
        echo "错误：--device 需要一个 UDID 参数" >&2
        exit 2
      fi
      DEVICE="$2"
      shift 2
      ;;
    --launch)
      DO_LAUNCH=1
      shift
      ;;
    --no-bump)
      DO_BUMP=0
      shift
      ;;
    --build-only)
      BUILD_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "错误：未知参数 $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/push-device.XXXXXX")"
PROJECT_YML_BACKUP="$TMP_DIR/project.yml.orig"
BUMPED=0
PROJECT_YML="$ROOT/project.yml"

on_exit() {
  local status=$?
  # 构建/安装失败时还原构建号，避免留下半成品改动
  if [ "$status" -ne 0 ] && [ "$BUMPED" = "1" ] && [ -f "$PROJECT_YML_BACKUP" ]; then
    cp "$PROJECT_YML_BACKUP" "$PROJECT_YML"
    echo "已还原 project.yml 的构建号（本次未成功）。" >&2
  fi
  rm -rf "$TMP_DIR"
}
trap on_exit EXIT

# 读取 ConstructionSafetyCamera target 的 CURRENT_PROJECT_VERSION（保持格式与注释，只改数字）
read_build_number() {
  awk '
    /^  ConstructionSafetyCamera:[[:space:]]*$/ { in_target = 1; next }
    in_target && /^  [A-Za-z0-9_]+:[[:space:]]*$/ { in_target = 0 }
    in_target && match($0, /CURRENT_PROJECT_VERSION: "[0-9]+"/) {
      line = $0
      sub(/.*CURRENT_PROJECT_VERSION: "/, "", line)
      sub(/".*/, "", line)
      print line
      exit
    }
  ' "$PROJECT_YML"
}

write_build_number() {
  local next="$1"
  local tmp="$TMP_DIR/project.yml.new"
  awk -v newver="$next" '
    BEGIN { done = 0; in_target = 0 }
    /^  ConstructionSafetyCamera:[[:space:]]*$/ { in_target = 1 }
    in_target && !done && /CURRENT_PROJECT_VERSION: "[0-9]+"/ {
      sub(/CURRENT_PROJECT_VERSION: "[0-9]+"/, "CURRENT_PROJECT_VERSION: \"" newver "\"")
      done = 1
    }
    in_target && /^  [A-Za-z0-9_]+:[[:space:]]*$/ && !/^  ConstructionSafetyCamera:[[:space:]]*$/ {
      in_target = 0
    }
    { print }
  ' "$PROJECT_YML" > "$tmp"
  if ! grep -q "CURRENT_PROJECT_VERSION: \"$next\"" "$tmp"; then
    echo "错误：未能更新 project.yml 的 CURRENT_PROJECT_VERSION" >&2
    exit 1
  fi
  cat "$tmp" > "$PROJECT_YML"
}

# 1. 检查工作区状态
#    已跟踪文件有改动 → 半成品，直接退出；未跟踪文件（新建的源码、本地工具目录等）
#    只警告不拦截——构建号递增本身也会让 project.yml 变脏，不能把未跟踪的本地目录当成阻塞。
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "错误：git 工作区有未提交的改动，请先提交或暂存再推送真机：" >&2
  git status --short --untracked-files=no >&2
  exit 1
fi
untracked="$(git status --porcelain | grep '^??' || true)"
if [ -n "$untracked" ]; then
  echo "提示：存在未跟踪文件（会参与编译，但不在本次提交里）：" >&2
  echo "$untracked" >&2
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "错误：未找到 xcodegen，请先 brew install xcodegen" >&2
  exit 1
fi

# 2. 递增构建号
CURRENT_VERSION="$(read_build_number)"
if [ -z "$CURRENT_VERSION" ]; then
  echo "错误：未能从 project.yml 读到 CURRENT_PROJECT_VERSION" >&2
  exit 1
fi
if [ "$DO_BUMP" = "1" ]; then
  EXPECTED_VERSION=$((CURRENT_VERSION + 1))
  cp "$PROJECT_YML" "$PROJECT_YML_BACKUP"
  write_build_number "$EXPECTED_VERSION"
  BUMPED=1
  echo "==> 构建号：$CURRENT_VERSION → $EXPECTED_VERSION"
else
  EXPECTED_VERSION="$CURRENT_VERSION"
  echo "==> 构建号保持：$EXPECTED_VERSION（--no-bump）"
fi

# 3. 生成 Xcode 工程
echo "==> xcodegen generate"
xcodegen generate

# 4. 构建真机包（必须用 -target，不能用 -scheme）
APP_PATH="$SYMROOT/Debug-iphoneos/ConstructionSafetyCamera.app"
APP_BIN="$APP_PATH/ConstructionSafetyCamera"
# 删掉旧二进制，强制本次重新链接——时间戳校验才有意义
if [ -f "$APP_BIN" ]; then
  rm -f "$APP_BIN"
fi

echo "==> xcodebuild（-target ConstructionSafetyCamera -sdk iphoneos）"
BUILD_START="$(date +%s)"
xcodebuild \
  -project ConstructionSafetyCamera.xcodeproj \
  -target ConstructionSafetyCamera \
  -sdk iphoneos \
  -configuration Debug \
  -allowProvisioningUpdates \
  SYMROOT="$SYMROOT" \
  OBJROOT="$OBJROOT" \
  OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' \
  build

# 5. 校验产物：防止「BUILD SUCCEEDED 但装的是旧包」
if [ ! -f "$APP_BIN" ]; then
  echo "错误：找不到产物二进制：$APP_BIN" >&2
  exit 1
fi

BIN_MTIME="$(stat -f %m "$APP_BIN")"
if [ "$BIN_MTIME" -le "$BUILD_START" ]; then
  echo "错误：产物二进制时间戳不晚于构建开始时间，可能没有重新编译/链接！" >&2
  echo "      构建开始：$BUILD_START，二进制时间：$BIN_MTIME（$APP_BIN）" >&2
  exit 1
fi
echo "==> 二进制时间戳校验通过（构建开始 $BUILD_START < 二进制 $BIN_MTIME）"

has_symbol() {
  local name="$1"
  # 不用 grep -q：在 pipefail 下它会提前退出导致上游 nm/strings 收到 SIGPIPE
  if nm -g "$APP_BIN" 2>/dev/null | grep -F "$name" >/dev/null; then
    return 0
  fi
  if strings -a "$APP_BIN" 2>/dev/null | grep -F "$name" >/dev/null; then
    return 0
  fi
  return 1
}

for symbol in HazardListView StaffingCalculator; do
  if ! has_symbol "$symbol"; then
    echo "错误：产物二进制缺少关键符号 $symbol，疑似旧包！" >&2
    exit 1
  fi
done
echo "==> 关键符号校验通过（HazardListView / StaffingCalculator）"

PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_PATH/Info.plist" 2>/dev/null || true)"
if [ "$PLIST_VERSION" != "$EXPECTED_VERSION" ]; then
  echo "错误：产物 Info.plist CFBundleVersion=$PLIST_VERSION，预期 $EXPECTED_VERSION" >&2
  exit 1
fi
echo "==> Info.plist 构建号校验通过（CFBundleVersion=$PLIST_VERSION）"

if [ "$BUILD_ONLY" = "1" ]; then
  echo "==> --build-only：跳过安装与启动。产物：$APP_PATH"
  exit 0
fi

# 6. 安装前截屏留档（尽力而为；设备锁屏/未连接时失败不阻断）
SHOT_PATH="$BUILD_DIR/pre-install-screenshot.png"
rm -f "$SHOT_PATH"
if xcrun devicectl device capture screenshot --device "$DEVICE" --destination "$SHOT_PATH" >/dev/null 2>&1; then
  echo "==> 安装前已截屏：$SHOT_PATH（可查看确认设备是否正在被使用；默认不自动启动 App）"
else
  echo "提示：安装前截屏失败（设备可能锁屏/未连接），继续安装。" >&2
fi

# 7. 安装
echo "==> 安装到设备 $DEVICE"
xcrun devicectl device install app --device "$DEVICE" "$APP_PATH"

# 8. 打印已装版本（devicectl device info apps 过滤本 App）
echo "==> 已安装版本（$BUNDLE_ID）"
APPS_INFO="$(xcrun devicectl device info apps --device "$DEVICE" 2>&1 || true)"
if printf '%s\n' "$APPS_INFO" | grep -F "$BUNDLE_ID" >/dev/null; then
  printf '%s\n' "$APPS_INFO" | awk -v id="$BUNDLE_ID" 'NR == 1 || index($0, id) > 0'
else
  printf '%s\n' "$APPS_INFO" | tail -20
  echo "提示：未能从 devicectl 输出中过滤到 $BUNDLE_ID，请人工核对上方列表。" >&2
fi

# 9. 可选启动
if [ "$DO_LAUNCH" = "1" ]; then
  echo "==> 启动 App"
  xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE_ID"
else
  echo "==> 未自动启动（需要启动请加 --launch）"
fi

echo "==> 完成：已推送构建号 $EXPECTED_VERSION 到 $DEVICE"
if [ "$BUMPED" = "1" ]; then
  echo "    记得提交 project.yml 的构建号改动：git add project.yml && git commit -m \"chore(build): 真机推送构建号递增至 $EXPECTED_VERSION\""
fi
