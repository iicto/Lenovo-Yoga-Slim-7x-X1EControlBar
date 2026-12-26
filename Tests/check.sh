#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
work="$(mktemp -d /tmp/yoga-check.XXXXXX)"
trap 'rm -rf "$work"' EXIT

args=(-swift-version 5 -module-cache-path "/tmp/x1e_swift_modcache_tests")
inc="/Library/Developer/CommandLineTools/usr/include/swift"
if [[ -f "$inc/module.modulemap" && -f "$inc/bridging.modulemap" ]]; then
    printf '// empty overlay\n' > "$work/empty.modulemap"
    cat > "$work/overlay.yaml" <<EOF
version: 0
case-sensitive: false
roots:
  - name: "${inc}"
    type: "directory"
    contents:
      - name: "module.modulemap"
        type: "file"
        external-contents: "${work}/empty.modulemap"
EOF
    args+=(-vfsoverlay "$work/overlay.yaml")
fi

for suite in verify_estimator verify_yoga verify_audio verify_net; do
    echo "== 运行测试: $suite =="
    swiftc "${args[@]}" Sources/{YogaPower,Models,NetworkSpeedMonitor,AudioStudio,AutoGovernor,CpuPowerEstimator}.swift "Tests/$suite.swift" -o "$work/$suite"
    "$work/$suite"
done

if [[ $# == 2 ]]; then
    "$work/verify_yoga" "$1" "$2"
fi
