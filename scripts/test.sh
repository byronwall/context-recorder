#!/usr/bin/env bash
# Runs the unit tests. With only the Command Line Tools installed, Swift Testing's framework lives outside
# the default search path, so point the compiler and linker at it.
set -euo pipefail
cd "$(dirname "$0")/.."
# The Command Line Tools' default SDK (27.x) needs a SwiftUIMacros plugin they don't ship.
export SDKROOT="${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk}"
flags=()
frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
if [[ "$(xcode-select -p)" == *CommandLineTools* && -d "$frameworks" ]]; then
  flags=(-Xswiftc "-F$frameworks" -Xlinker "-F$frameworks" -Xlinker -rpath -Xlinker "$frameworks")
  # Newer Command Line Tools keep Testing's lib_TestingInterop.dylib beside the frameworks, not in them.
  interop="$(xcode-select -p)/Library/Developer/usr/lib"
  [[ -f "$interop/lib_TestingInterop.dylib" ]] && flags+=(-Xlinker -rpath -Xlinker "$interop")
  # They also keep the Testing macro plugin in a subfolder the compiler doesn't search.
  plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
  [[ -d "$plugins" ]] && flags+=(-Xswiftc -plugin-path -Xswiftc "$plugins")
fi
swift test "${flags[@]}" "$@"
