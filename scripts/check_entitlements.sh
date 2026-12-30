#!/usr/bin/env bash
# check_entitlements.sh <app>: ends with 1 if a debugger may attach, if the microphone or AppleScript is missing, or if that cannot be read.
set -euo pipefail
app=$1
entitlements=$(codesign -d --entitlements - --xml "$app" 2>/dev/null) || { echo "cannot read the entitlements of $app" >&2; exit 1; }
value() { /usr/libexec/PlistBuddy -c "Print :$1" /dev/stdin <<<"$entitlements" 2>/dev/null || true; }
if [[ $(value com.apple.security.get-task-allow) == true ]]; then echo "$app lets a debugger attach" >&2; exit 1; fi
if [[ $(value com.apple.security.device.audio-input) != true ]]; then echo "$app may not use the microphone" >&2; exit 1; fi
if [[ $(value com.apple.security.automation.apple-events) != true ]]; then echo "$app may not run AppleScript" >&2; exit 1; fi
