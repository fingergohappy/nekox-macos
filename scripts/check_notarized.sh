#!/usr/bin/env bash
# check_notarized.sh <dmg>: ends with 1 unless macOS opens the DMG and the app in it at once, as it comes from the internet.
# It says what macOS says. The app is not started.
set -euo pipefail
dmg=$1
work=$(mktemp -d "${TMPDIR:-/tmp}/nekox-check.XXXXXX")
trap 'hdiutil detach -quiet "$work/mount" 2>/dev/null || true; rm -rf "$work"' EXIT
fail() { echo "$*" >&2; exit 1; }
quarantine() { xattr -w com.apple.quarantine "0081;$(printf %x "$(date +%s)");Safari;" "$1"; }

cp "$dmg" "$work/Nekox.dmg"
quarantine "$work/Nekox.dmg"
xcrun stapler validate "$work/Nekox.dmg"
spctl -a -vv -t open --context context:primary-signature "$work/Nekox.dmg" 2>&1 | tee "$work/dmg.txt" | grep -v '^origin='
grep -q '^source=Notarized Developer ID$' "$work/dmg.txt" || fail "the DMG is not notarized"

mkdir "$work/mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/mount" "$work/Nekox.dmg"
ditto "$work/mount/Nekox.app" "$work/Nekox.app"
app=$work/Nekox.app
quarantine "$app"
xcrun stapler validate "$app"
spctl -a -vv -t exec "$app" 2>&1 | tee "$work/app.txt" | grep -v '^origin='
grep -q '^source=Notarized Developer ID$' "$work/app.txt" || fail "the app is not notarized"

# Every program and library in it, not only the main one.
count=0
while IFS= read -r -d '' file; do
  [[ $(file -b "$file") == *Mach-O* ]] || continue
  codesign --verify --strict "$file" || fail "$file has no valid signature"
  codesign -dvv "$file" > "$work/signature.txt" 2>&1
  grep -q '^CodeDirectory .*flags=.*runtime' "$work/signature.txt" || fail "$file has no hardened runtime"
  grep -q '^Timestamp=' "$work/signature.txt" || fail "$file has no secure timestamp"
  if codesign -d --entitlements - --xml "$file" 2>/dev/null | grep -q get-task-allow; then fail "$file lets a debugger attach"; fi
  echo "signed: ${file#"$app/"}"
  count=$((count + 1))
done < <(find "$app" -type f -print0)
[[ $count -gt 0 ]] || fail "there is no program in the app"
