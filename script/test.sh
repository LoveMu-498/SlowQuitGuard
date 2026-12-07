#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"
mkdir -p "$ROOT_DIR/.build/tmp" "$ROOT_DIR/.build/ModuleCache" "$ROOT_DIR/build/logs"
export TMPDIR="$ROOT_DIR/.build/tmp/"
export CLANG_MODULE_CACHE_PATH="$ROOT_DIR/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT_DIR/.build/ModuleCache"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
DEPLOYMENT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$ROOT_DIR/Resources/Info.plist")"
xcrun swift test --package-path "$ROOT_DIR" --scratch-path "$ROOT_DIR/.build" \
  --cache-path "$ROOT_DIR/.build/cache" --config-path "$ROOT_DIR/.build/config" \
  --security-path "$ROOT_DIR/.build/security" -j 4 \
  -Xlinker -platform_version -Xlinker macos -Xlinker "$DEPLOYMENT_VERSION" -Xlinker "$SDK_VERSION" \
  "$@" 2>&1 | tee "$ROOT_DIR/build/logs/tests.log"
