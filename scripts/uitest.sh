#!/bin/zsh
# Runs XCUITest regression suite on ephemeral iPhone and iPad Simulators (no pre-existing simulators touched).
# Auto-selects the newest installed iOS Simulator runtime supporting both iPhone and iPad.
# Preserves full xcodebuild logs under build/Logs/ and prints real failure diagnostics on non-zero exit.
set -uo pipefail
cd "${0:A:h}/.."

DD="build/DerivedDataUITests"
LOG_DIR="build/Logs"
IPHONE_LOG="$LOG_DIR/uitest-iphone.log"
IPAD_LOG="$LOG_DIR/uitest-ipad.log"
IPHONE_UDID=""
IPAD_UDID=""

mkdir -p "$LOG_DIR"

resolve_simulator_spec() {
    python3 - <<'PY'
import json
import subprocess
import sys

raw = subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "available", "-j"])
data = json.loads(raw)

def version_key(ver):
    parts = []
    for token in str(ver).split("."):
        try:
            parts.append(int(token))
        except ValueError:
            parts.append(0)
    return tuple(parts)

candidates = []
for rt in data.get("runtimes", []):
    if not rt.get("isAvailable"):
        continue
    if rt.get("platform") != "iOS" and not str(rt.get("identifier", "")).startswith("com.apple.CoreSimulator.SimRuntime.iOS-"):
        continue
    dts = rt.get("supportedDeviceTypes", [])
    iphones = [d for d in dts if d.get("productFamily") == "iPhone"]
    ipads = [d for d in dts if d.get("productFamily") == "iPad"]
    if iphones and ipads:
        candidates.append((version_key(rt.get("version", "0")), rt, iphones, ipads))

if not candidates:
    sys.stderr.write("ERROR: No available iOS Simulator runtime supporting both iPhone and iPad.\n")
    sys.exit(1)

candidates.sort(key=lambda item: item[0], reverse=True)
_, rt, iphones, ipads = candidates[0]

def pick_iphone(items):
    for d in items:
        name = d.get("name", "")
        if "Pro" in name and "Max" not in name:
            return d["identifier"]
    return items[0]["identifier"]

def pick_ipad(items):
    for d in items:
        name = d.get("name", "")
        if "Pro" in name and ("13-inch" in name or "12.9-inch" in name):
            return d["identifier"]
    for d in items:
        if "Pro" in d.get("name", ""):
            return d["identifier"]
    return items[0]["identifier"]

print(rt["identifier"])
print(pick_iphone(iphones))
print(pick_ipad(ipads))
PY
}

typeset -a SIM_SPEC
SIM_SPEC=("${(@f)$(resolve_simulator_spec)}")
if (( ${#SIM_SPEC[@]} < 3 )); then
    echo "ERROR: Failed to auto-detect an available iOS Simulator runtime and device types."
    exit 1
fi

RUNTIME="${SIM_RUNTIME:-${SIM_SPEC[1]}}"
IPHONE_TYPE="${SIM_IPHONE_TYPE:-${SIM_SPEC[2]}}"
IPAD_TYPE="${SIM_IPAD_TYPE:-${SIM_SPEC[3]}}"

echo "Using Simulator runtime: $RUNTIME"
echo "  iPhone device type:    $IPHONE_TYPE"
echo "  iPad device type:      $IPAD_TYPE"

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
