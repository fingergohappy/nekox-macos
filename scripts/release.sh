#!/usr/bin/env bash
# Builds the DMGs of a tag for both kinds of Mac. With --publish it also makes the GitHub release.
# Any other commit works too, for a test: its packages are named after the commit, and cannot be published.
#
# Without settings the app is signed ad hoc, and macOS stops it at the first start. For packages that open at once, set these in the
# environment or in release.env, which git ignores. Names of people, teams and certificates stay out of this repository.
#   NEKOX_TEAM            the team of the "Developer ID Application" certificate in the keychain
#   NEKOX_NOTARY_PROFILE  what "xcrun notarytool store-credentials" was told to call the credentials: nekox-notary if this is not set
#   SPARKLE_BIN           the folder "bin" of https://github.com/sparkle-project/Sparkle/releases. Without it there are no lists of
#                         updates (appcast-*.xml), and so nothing that a Nekox could update itself to. --publish needs it
#   NEKOX_ACCOUNT         what Sparkle's generate_keys was told to call the key: nekox if this is not set
# Signing needs the keychain, so run it in a terminal of the Mac itself and not over ssh.
set -euo pipefail
cd "$(dirname "$0")/.."

publish=
if [[ ${1:-} == --publish ]]; then
  publish=1
  shift
fi
ref=${1:?usage: release.sh [--publish] TAG}
repo=fingergohappy/nekox-macos
root=$PWD
scripts=$root/scripts
out=$root/dist
if [[ -f release.env ]]; then source ./release.env; fi
team=${NEKOX_TEAM:-}
profile=${NEKOX_NOTARY_PROFILE:-nekox-notary}
identity="Developer ID Application"

if git show-ref --verify --quiet "refs/tags/$ref"; then
  commit=refs/tags/$ref name=$ref version=${ref#v}
elif [[ $publish ]]; then
  echo "$ref is not a tag" >&2
  exit 1
else
  commit=$(git rev-parse --verify "$ref^{commit}")
  version=$(git describe --tags --abbrev=0 "$commit")
  version=${version#v} name=$(git rev-parse --short "$commit")
fi
tools=${SPARKLE_BIN:-}
account=${NEKOX_ACCOUNT:-nekox}
# Better now than after the build.
if [[ $publish && ! $team ]]; then
  echo "NEKOX_TEAM is not set. macOS would not open $ref, and forget what the user has allowed" >&2
  exit 1
fi
if [[ $publish && ! $tools ]]; then
  echo "SPARKLE_BIN is not set, so nobody could update to $ref" >&2
  exit 1
fi
if [[ $tools && ! ( -x $tools/generate_appcast && -x $tools/sign_update ) ]]; then
  echo "there are no tools of Sparkle in $tools" >&2
  exit 1
fi
if [[ $team ]] && ! xcrun notarytool history --keychain-profile "$profile" > /dev/null; then
  echo "there are no credentials for Apple's notary service called $profile" >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/nekox-release.XXXXXX")
trap 'rm -rf "$work"' EXIT

# The tag is built, whatever is checked out here.
git archive "$commit" | tar -x -C "$work"
mkdir -p "$out"
cd "$work"
xcodegen generate

signing=(CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO)
if [[ $team ]]; then
  signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$team"
    ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp)
fi

# Sends a file to Apple and waits for the answer. If it is no, Apple says why.
notarize() {
  local answer=$work/notary.plist status id try
  # Without an answer it was mostly the network: a build is too long to do it again for that.
  for try in 1 2 3; do
    xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --timeout 2h --output-format plist > "$answer" || true
    status=$(plutil -extract status raw -o - "$answer" 2>/dev/null || true)
    if [[ $status || $try == 3 ]]; then break; fi
    echo "no answer for ${1##*/}, trying again" >&2
    sleep 20
  done
  id=$(plutil -extract id raw -o - "$answer" 2>/dev/null || true)
  if [[ $status == Accepted ]]; then
    echo "notarized: ${1##*/}, submission $id"
    return
  fi
  echo "Apple did not notarize ${1##*/}: ${status:-no answer}" >&2
  if [[ $id ]]; then xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true; fi
  return 1
}

files=()
for arch in arm64 x86_64; do
  xcodebuild -quiet -project Nekox.xcodeproj -scheme Nekox -configuration Release \
    -destination "generic/platform=macOS" \
    -clonedSourcePackagesDirPath "$root/.build/swiftpm" -derivedDataPath "$work/dd-$arch" \
    ARCHS="$arch" ONLY_ACTIVE_ARCH=NO \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$(git -C "$root" rev-list --count "$commit")" \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_STYLE=debugging \
    "${signing[@]}" build
  app=$work/dd-$arch/Build/Products/Release/Nekox.app
  lipo -archs "$app/Contents/MacOS/Nekox" | grep -qx "$arch"
  if [[ $team ]]; then "$scripts/sign_sparkle.sh" "$app" "$identity" --timestamp; else "$scripts/sign_sparkle.sh" "$app" -; fi
  "$scripts/check_entitlements.sh" "$app"
  # The debug symbols name every folder of the build. Those of this Mac are nobody's business.
  if grep -raqF -e "$root/" -e "${work##*/}" "$app"; then
    echo "the app names folders of this Mac" >&2
    exit 1
  fi
  file=Nekox-$name-macos-$arch.dmg
  if [[ $team ]]; then
    # The app gets a ticket of its own, for a Mac that is offline when it opens the app.
    ditto -c -k --keepParent "$app" "$work/$arch.zip"
    notarize "$work/$arch.zip"
    xcrun stapler staple "$app"
  fi
  "$scripts/package_dmg.sh" "$app" "$out/$file" Nekox
  if [[ $team ]]; then
    codesign --sign "$identity" --timestamp "$out/$file"
    notarize "$out/$file"
    xcrun stapler staple "$out/$file"
    "$scripts/check_notarized.sh" "$out/$file"
  fi
  files+=("$file")
  if [[ $tools ]]; then
    # Only this one version, because every release has a list of its own.
    updates=$work/updates-$arch list=appcast-$arch.xml
    url=https://github.com/$repo/releases/download/$ref
    mkdir "$updates"
    cp "$out/$file" "$updates/"
    "$tools/generate_appcast" --account "$account" --maximum-deltas 0 --download-url-prefix "$url/" \
      --link "https://github.com/$repo" -o "$updates/$list" "$updates"
    xcrun swift "$scripts/check_appcast.swift" "$app" "$updates/$list" "$out/$file" "$url/$file"
    "$tools/sign_update" --account "$account" --verify "$updates/$list"
    mv "$updates/$list" "$out/$list"
    files+=("$list")
  fi
done
cd "$out"
shasum -a 256 "${files[@]}" | tee SHA256SUMS.txt

if [[ $publish ]]; then
  cat > "$work/notes.md" <<EOF
| Mac | Package |
| --- | --- |
| Apple Silicon | \`Nekox-$ref-macos-arm64.dmg\` |
| Intel | \`Nekox-$ref-macos-x86_64.dmg\` |
EOF
  # One after the other: gh sends a file again after a network error, and that ends a parallel upload.
  gh release create "$ref" --repo "$repo" --draft --verify-tag --title "Nekox $ref" \
    --notes-file "$work/notes.md" --generate-notes
  for file in "${files[@]}" SHA256SUMS.txt; do
    gh release upload "$ref" "$file" --repo "$repo" --clobber
  done
  # What the others will get, and nothing else.
  mkdir "$work/there"
  gh release download "$ref" --repo "$repo" --dir "$work/there"
  if ! { cmp SHA256SUMS.txt "$work/there/SHA256SUMS.txt" && (cd "$work/there" && shasum -a 256 -c SHA256SUMS.txt) &&
    [[ $(ls -A "$work/there" | sort) == "$(printf '%s\n' "${files[@]}" SHA256SUMS.txt | sort)" ]]; }; then
    echo "the files of the draft are not those that were made here, so it stays a draft" >&2
    exit 1
  fi
  gh release edit "$ref" --repo "$repo" --draft=false
fi
