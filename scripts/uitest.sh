#!/bin/zsh
# Runs XCUITest regression suite on ephemeral iPhone and iPad Simulators (no pre-existing simulators touched).
# Preserves full xcodebuild logs under build/Logs/ and prints real failure diagnostics on non-zero exit.
set -uo pipefail
cd "${0:A:h}/.."

RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-0"
IPHONE_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"
IPAD_TYPE="com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB"
DD="build/DerivedDataUITests"
LOG_DIR="build/Logs"
IPHONE_LOG="$LOG_DIR/uitest-iphone.log"
IPAD_LOG="$LOG_DIR/uitest-ipad.log"
IPHONE_UDID=""
IPAD_UDID=""

mkdir -p "$LOG_DIR"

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

print_failure_diagnostics() {
    local label="$1"
    local log_file="$2"
    echo "=== FAILURE DIAGNOSTICS ($label) ==="
    echo "Full log preserved at: $log_file"
    grep -n -E "error:|Assertion Failure|failed \(|fatal error|Terminating app|CRASH|Unable to|xcodebuild: error:" "$log_file" | tail -n 40 || true
    echo "--- Last 40 lines of $log_file ---"
    tail -n 40 "$log_file" || true
}

run_xcodebuild_logged() {
    local label="$1"
    local log_file="$2"
    shift 2

    : > "$log_file"
    "$@" 2>&1 | tee "$log_file" | grep --line-buffered -E "Test Case|Test Suite|TEST (SUCCEEDED|FAILED)|Assertion Failure|error:"
    local rc=${pipestatus[1]}
    if (( rc != 0 )); then
        print_failure_diagnostics "$label" "$log_file"
        return "$rc"
    fi
    return 0
}

echo "=== Running iPhone UI Test Suite ==="
IPHONE_UDID=$(xcrun simctl create "DS-UITest-iPhone" "$IPHONE_TYPE" "$RUNTIME") || {
    echo "ERROR: Failed to create ephemeral iPhone simulator ($IPHONE_TYPE / $RUNTIME)"
    exit 1
}
if [[ -z "$IPHONE_UDID" ]]; then
    echo "ERROR: Empty iPhone simulator UDID"
    exit 1
fi
xcrun simctl boot "$IPHONE_UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$IPHONE_UDID" -b >/dev/null || {
    echo "ERROR: iPhone simulator $IPHONE_UDID failed to boot"
    exit 1
}

run_xcodebuild_logged "iPhone" "$IPHONE_LOG" \
  xcodebuild test \
  -project DeepSeekChat.xcodeproj \
  -scheme DeepSeekChat \
  -destination "id=$IPHONE_UDID" \
  -derivedDataPath "$DD" \
  CODE_SIGNING_ALLOWED=NO \
  OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' \
  -only-testing:DeepSeekChatUITests
rc=$?
if (( rc != 0 )); then
    echo "uitest (iPhone) exit: $rc"
    exit "$rc"
fi

xcrun simctl shutdown "$IPHONE_UDID" >/dev/null 2>&1 || true
xcrun simctl delete "$IPHONE_UDID" >/dev/null 2>&1 || true
IPHONE_UDID=""

echo "=== Running iPad Multi-Window, Draft Isolation & Onboarding UI Tests ==="
IPAD_UDID=$(xcrun simctl create "DS-UITest-iPad" "$IPAD_TYPE" "$RUNTIME") || {
    echo "ERROR: Failed to create ephemeral iPad simulator ($IPAD_TYPE / $RUNTIME)"
    exit 1
}
if [[ -z "$IPAD_UDID" ]]; then
    echo "ERROR: Empty iPad simulator UDID"
    exit 1
fi
xcrun simctl boot "$IPAD_UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$IPAD_UDID" -b >/dev/null || {
    echo "ERROR: iPad simulator $IPAD_UDID failed to boot"
    exit 1
}

run_xcodebuild_logged "iPad" "$IPAD_LOG" \
  xcodebuild test-without-building \
  -project DeepSeekChat.xcodeproj \
  -scheme DeepSeekChat \
  -destination "id=$IPAD_UDID" \
  -derivedDataPath "$DD" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DeepSeekChatUITests/DeepSeekChatUITests/testIPadMultiWindowIsolation \
  -only-testing:DeepSeekChatUITests/DeepSeekChatUITests/testIPadPerWindowNewChatDraftIsolation \
  -only-testing:DeepSeekChatUITests/DeepSeekChatUITests/testOnboardingDismissFlow
rc=$?
if (( rc != 0 )); then
    echo "uitest (iPad) exit: $rc"
    exit "$rc"
fi

echo "uitest logs saved at: $IPHONE_LOG and $IPAD_LOG"
echo "uitest exit: 0"
exit 0
