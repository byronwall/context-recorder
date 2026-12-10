#!/usr/bin/env bash
# Runs the unit tests. With only the Command Line Tools installed, Swift Testing's framework lives outside
# the default search path, so point the compiler and linker at it.
set -euo pipefail
cd "$(dirname "$0")/.."
flags=()
frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
if [[ "$(xcode-select -p)" == *CommandLineTools* && -d "$frameworks" ]]; then
  flags=(-Xswiftc "-F$frameworks" -Xlinker "-F$frameworks" -Xlinker -rpath -Xlinker "$frameworks")
  # Newer Command Line Tools keep Testing's lib_TestingInterop.dylib beside the frameworks, not in them.
  interop="$(xcode-select -p)/Library/Developer/usr/lib"
  [[ -f "$interop/lib_TestingInterop.dylib" ]] && flags+=(-Xlinker -rpath -Xlinker "$interop")
fi
swift test "${flags[@]}" "$@"
