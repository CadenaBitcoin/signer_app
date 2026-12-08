#!/usr/bin/env bash
# Read-only check that the native library version is declared consistently.
# Usage:  tool/check_native_lib_version.sh [repo-root]
#
# The native library (dlcplazacryptlib, the C-interface wrapper in flutter_plugin/src) reports its version through lib_version_c,
# and the Flutter plugin refuses a library of any other version (docs/NATIVE_LIBRARY_BUILD.md).
# The expected version is written in three places, which must agree:
#   1. flutter_plugin/Cargo.toml                                  [package] version
#   2. flutter_plugin/flutter_plugin/lib/dlc_wallet.dart           expectedNativeLibVersion (Android FFI)
#   3. flutter_plugin/flutter_plugin/ios/Classes/DlcWalletPlugin.m kExpectedNativeLibVersion (iOS plugin)
# It does not check the committed binaries: the workflow that builds them (native-libs.yml) does.
# Exit status: 0 consistent, 1 inconsistent or missing.
set -euo pipefail

root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
cargo="$root/flutter_plugin/Cargo.toml"
dart="$root/flutter_plugin/flutter_plugin/lib/dlc_wallet.dart"
objc="$root/flutter_plugin/flutter_plugin/ios/Classes/DlcWalletPlugin.m"

# The first `version = "..."` line, which is the one of [package] (it precedes [lib] and [dependencies]).
v_cargo="$(sed -n -E 's/^version[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$cargo" | head -n 1)"
v_dart="$(sed -n -E "s/^const String expectedNativeLibVersion = '([^']+)';.*/\1/p" "$dart")"
v_objc="$(sed -n -E 's/^static NSString \*const kExpectedNativeLibVersion = @"([^"]+)";.*/\1/p' "$objc")"

fail=0
for pair in "Cargo.toml:$v_cargo" "dlc_wallet.dart:$v_dart" "DlcWalletPlugin.m:$v_objc"; do
  if [ -z "${pair#*:}" ]; then
    echo "FAIL: no native library version found in ${pair%%:*}"
    fail=1
  fi
done
if [ "$fail" -eq 0 ] && { [ "$v_cargo" != "$v_dart" ] || [ "$v_cargo" != "$v_objc" ]; }; then
  echo "FAIL: native library versions differ: Cargo.toml $v_cargo, dlc_wallet.dart $v_dart, DlcWalletPlugin.m $v_objc"
  fail=1
fi
if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: native library version $v_cargo (Cargo.toml, dlc_wallet.dart, DlcWalletPlugin.m)"
