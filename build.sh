#!/bin/bash
set -euo pipefail

# 在本地或 Yoga 远端构建 X1EControlBar.app v2.0.0（纯 SwiftUI + AppKit 原生菜单栏控制中心）
APP_NAME="X1EControlBar"
APP_VERSION="2.0.0"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="${BUILD_DIR_OVERRIDE:-${SCRIPT_DIR}/build}"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RES_DIR="${CONTENTS_DIR}/Resources"

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RES_DIR}"

cp "${SCRIPT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
if [ -f "${SCRIPT_DIR}/NOTICE" ]; then
    cp "${SCRIPT_DIR}/NOTICE" "${RES_DIR}/NOTICE"
fi

# 写入当前 Git 短提交哈希供「关于、更新与开源致谢」窗口展示
GIT_COMMIT="$(git -C "${SCRIPT_DIR}" rev-parse --short HEAD 2>/dev/null || true)"
if [ -n "${GIT_COMMIT}" ]; then
    /usr/libexec/PlistBuddy -c "Delete :X1EGitCommit" "${CONTENTS_DIR}/Info.plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :X1EGitCommit string ${GIT_COMMIT}" "${CONTENTS_DIR}/Info.plist"
fi

ARCH="${TARGET_ARCH:-$(uname -m)}"
# 默认使用 macosx15.0 作为最低部署目标，编译产物可同时原生兼容 macOS 15 / 26 / 27
if [ "${ARCH}" = "arm64" ]; then
    TARGET_TRIPLE="${TARGET_TRIPLE_OVERRIDE:-arm64-apple-macosx15.0}"
else
    TARGET_TRIPLE="${TARGET_TRIPLE_OVERRIDE:-x86_64-apple-macosx15.0}"
fi

plutil -lint "${CONTENTS_DIR}/Info.plist"

# 兼容某些升级过 CommandLineTools 的 Mac（同时残留旧版 module.modulemap 与新版 bridging.modulemap 引发 SwiftBridging 冲突）
EXTRA_SWIFTC_ARGS=()
CLT_SWIFT_INC="/Library/Developer/CommandLineTools/usr/include/swift"
if [ -f "${CLT_SWIFT_INC}/module.modulemap" ] && [ -f "${CLT_SWIFT_INC}/bridging.modulemap" ]; then
    VFS_TMP_DIR="$(mktemp -d /tmp/x1e_vfs_XXXXXX)"
    trap 'rm -rf "${VFS_TMP_DIR}"' EXIT
    printf '// empty overlay\n' > "${VFS_TMP_DIR}/empty.modulemap"
    cat > "${VFS_TMP_DIR}/clt_fix.yaml" <<EOF
version: 0
case-sensitive: false
roots:
  - name: "${CLT_SWIFT_INC}"
    type: "directory"
    contents:
      - name: "module.modulemap"
        type: "file"
        external-contents: "${VFS_TMP_DIR}/empty.modulemap"
EOF
    EXTRA_SWIFTC_ARGS+=(-vfsoverlay "${VFS_TMP_DIR}/clt_fix.yaml")
fi

CPU_JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
echo "== 编译 ${APP_NAME} v${APP_VERSION} (${TARGET_TRIPLE}, ${CPU_JOBS} 核并发) =="
swiftc \
    -O \
    -whole-module-optimization \
    -num-threads "${CPU_JOBS}" \
    -swift-version 5 \
    -target "${TARGET_TRIPLE}" \
    -module-cache-path "/tmp/x1e_swift_modcache_${ARCH}" \
    "${EXTRA_SWIFTC_ARGS[@]}" \
    -framework AppKit \
    -framework SwiftUI \
    -framework Combine \
    -framework CoreAudio \
    -framework CoreGraphics \
    -framework CoreServices \
    -framework ApplicationServices \
    -framework SystemConfiguration \
    -framework Security \
    -framework IOKit \
    -framework ServiceManagement \
    "${SCRIPT_DIR}/Sources/YogaPower.swift" \
    "${SCRIPT_DIR}/Sources/Models.swift" \
    "${SCRIPT_DIR}/Sources/SystemMetricsCollector.swift" \
    "${SCRIPT_DIR}/Sources/NetworkSpeedMonitor.swift" \
    "${SCRIPT_DIR}/Sources/AudioStudio.swift" \
    "${SCRIPT_DIR}/Sources/AutoGovernor.swift" \
    "${SCRIPT_DIR}/Sources/CpuPowerEstimator.swift" \
    "${SCRIPT_DIR}/Sources/SystemBridge.swift" \
    "${SCRIPT_DIR}/Sources/QuickControlsManager.swift" \
    "${SCRIPT_DIR}/Sources/BootSwitchManager.swift" \
    "${SCRIPT_DIR}/Sources/UpdateChecker.swift" \
    "${SCRIPT_DIR}/Sources/MenuBarRenderer.swift" \
    "${SCRIPT_DIR}/Sources/TelemetryStore.swift" \
    "${SCRIPT_DIR}/Sources/PowerCurveView.swift" \
    "${SCRIPT_DIR}/Sources/AudioStudioView.swift" \
    "${SCRIPT_DIR}/Sources/BentoOverviewCards.swift" \
    "${SCRIPT_DIR}/Sources/CustomizeView.swift" \
    "${SCRIPT_DIR}/Sources/DashboardView.swift" \
    "${SCRIPT_DIR}/Sources/AppController.swift" \
    "${SCRIPT_DIR}/Sources/main.swift" \
    -o "${MACOS_DIR}/${APP_NAME}"

chmod 755 "${MACOS_DIR}/${APP_NAME}"
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "== 构建完成：${APP_BUNDLE} =="
