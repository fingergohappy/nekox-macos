#!/usr/bin/env bash
# sign_sparkle.sh APP IDENTITY [FLAG...]: Xcode signs Sparkle, but not the programs inside of it, and Apple does not notarize an app
# with a program that somebody else has signed. This signs them from the inside to the outside, and the app last, which keeps what it
# may do.
set -euo pipefail
app=$1 identity=$2
shift 2
framework=$app/Contents/Frameworks/Sparkle.framework
inside=$framework/Versions/Current

parts=("$inside/XPCServices/Installer.xpc" "$inside/XPCServices/Downloader.xpc" "$inside/Autoupdate" "$inside/Updater.app")
for part in "${parts[@]}"; do
  [[ -e $part ]] || { echo "Sparkle has no ${part##*/}" >&2; exit 1; }
  codesign --force --sign "$identity" --options runtime --preserve-metadata=identifier,entitlements "$@" "$part"
done
# A program that a later Sparkle brings must not go out with the signature that it came with.
while IFS= read -r -d '' file; do
  [[ $(file -b "$file") == *Mach-O* ]] || continue
  known=
  for part in "${parts[@]}" "$inside/Sparkle"; do
    if [[ $file == "$(cd "$inside" && pwd -P)${part#"$inside"}"* ]]; then known=1; fi
  done
  [[ $known ]] || { echo "Sparkle has a program that is not known here: ${file#"$app/"}" >&2; exit 1; }
done < <(find "$(cd "$framework" && pwd -P)" -type f -print0)
codesign --force --sign "$identity" --options runtime "$@" "$framework"
codesign --force --sign "$identity" --preserve-metadata=identifier,entitlements,flags,runtime "$@" "$app"
codesign --verify --deep --strict "$app"
