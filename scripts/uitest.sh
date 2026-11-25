#!/bin/zsh
# Runs XCUITest regression suite on ephemeral iPhone and iPad Simulators (no pre-existing simulators touched).
set -euo pipefail
cd "${0:A:h}/.."

RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-0"
IPHONE_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"
IPAD_TYPE="com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB"
DD="build/DerivedDataUITests"
IPHONE_UDID=""
IPAD_UDID=""

cleanup() {
    if [[ -n "$IPHONE_UDID" ]]; then
        xcrun simctl shutdown "$IPHONE_UDID" >/dev/null 2>&1 || true
        xcrun simctl delete "$IPHONE_UDID" >/dev/null 2>&1 || true
    fi
    if [[ -n "$IPAD_UDID" ]]; then
        xcrun simctl shutdown "$IPAD_UDID" >/dev/null 2>&1 || true
        xcrun simctl delete "$IPAD_UDID" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

echo "=== Running iPhone UI Test Suite ==="
IPHONE_UDID=$(xcrun simctl create "DS-UITest-iPhone" "$IPHONE_TYPE" "$RUNTIME")
xcrun simctl boot "$IPHONE_UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$IPHONE_UDID" -b >/dev/null

xcodebuild test \
  -project DeepSeekChat.xcodeproj \
  -scheme DeepSeekChat \
  -destination "id=$IPHONE_UDID" \
  -derivedDataPath "$DD" \
  CODE_SIGN_ALLOWED=NO \
  OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' \
  -only-testing:DeepSeekChatUITests 2>&1 \
  | grep -E "Test Case|Test Suite|TEST (SUCCEEDED|FAILED)|error:"
rc=${pipestatus[1]}
if (( rc != 0 )); then
    echo "uitest (iPhone) exit: $rc"
    exit $rc
fi

xcrun simctl shutdown "$IPHONE_UDID" >/dev/null 2>&1 || true
xcrun simctl delete "$IPHONE_UDID" >/dev/null 2>&1 || true
IPHONE_UDID=""

echo "=== Running iPad Multi-Window & Onboarding UI Tests ==="
IPAD_UDID=$(xcrun simctl create "DS-UITest-iPad" "$IPAD_TYPE" "$RUNTIME")
xcrun simctl boot "$IPAD_UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$IPAD_UDID" -b >/dev/null

xcodebuild test-without-building \
  -project DeepSeekChat.xcodeproj \
  -scheme DeepSeekChat \
  -destination "id=$IPAD_UDID" \
  -derivedDataPath "$DD" \
  -only-testing:DeepSeekChatUITests/DeepSeekChatUITests/testIPadMultiWindowIsolation \
  -only-testing:DeepSeekChatUITests/DeepSeekChatUITests/testOnboardingDismissFlow 2>&1 \
  | grep -E "Test Case|Test Suite|TEST (SUCCEEDED|FAILED)|error:"
rc=${pipestatus[1]}
echo "uitest exit: $rc"
exit $rc
