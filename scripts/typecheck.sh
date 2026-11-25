#!/bin/zsh
# Fast Swift type-check. With no arguments, checks the entire DeepSeekChat target.
# Usage: scripts/typecheck.sh [extra-files...]
cd "${0:A:h}/.."
if (( $# == 0 )); then
  FILES=(DeepSeekChat/**/*.swift)
else
  FILES=(DeepSeekChat/Core/**/*.swift "$@")
fi
xcrun -sdk iphonesimulator swiftc -typecheck -target arm64-apple-ios18.0-simulator \
  -swift-version 5 -disable-sandbox -module-cache-path build/ModuleCache -module-name DeepSeekChat \
  "${FILES[@]}" 2>&1 | grep -E "error:|warning:" | sort -u
rc=${pipestatus[1]}
echo "typecheck exit: $rc"
exit $rc
