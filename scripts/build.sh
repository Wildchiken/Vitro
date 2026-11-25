#!/bin/zsh
# Full app build for the iOS Simulator (no signing).
# Usage: scripts/build.sh [derived-data-dir]   (use a unique dir when building in parallel)
cd "${0:A:h}/.."
DD="${1:-build/DerivedData}"
xcodebuild -project DeepSeekChat.xcodeproj -scheme DeepSeekChat \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" \
  CODE_SIGNING_ALLOWED=NO OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' build 2>&1 \
  | grep -E "error:|warning: |BUILD (SUCCEEDED|FAILED)" | grep -vE "Sim|appintents|Logging" | sort -u
rc=${pipestatus[1]}
echo "build exit: $rc"
exit $rc
