#!/usr/bin/env bash
# Builds the DMGs of a tag for both kinds of Mac. With --publish it also makes the GitHub release.
set -euo pipefail
cd "$(dirname "$0")/.."

publish=
if [[ ${1:-} == --publish ]]; then
  publish=1
  shift
fi
tag=${1:?usage: release.sh [--publish] TAG}
repo=fingergohappy/nekox-macos
root=$PWD
out=$root/dist
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The tag is built, whatever is checked out here.
git archive "refs/tags/$tag" | tar -x -C "$work"
mkdir -p "$out"
cd "$work"
xcodegen generate
files=()
for arch in arm64 x86_64; do
  xcodebuild -quiet -project Nekox.xcodeproj -scheme Nekox -configuration Release \
    -destination "generic/platform=macOS" \
    -clonedSourcePackagesDirPath "$root/.build/swiftpm" -derivedDataPath "$work/dd-$arch" \
    ARCHS="$arch" ONLY_ACTIVE_ARCH=NO \
    MARKETING_VERSION="${tag#v}" CURRENT_PROJECT_VERSION="$(git -C "$root" rev-list --count "$tag")" \
    CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO build
  app=$work/dd-$arch/Build/Products/Release/Nekox.app
  lipo -archs "$app/Contents/MacOS/Nekox" | grep -qx "$arch"
  codesign --verify --deep --strict "$app"
  if codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q get-task-allow; then
    echo "$app lets a debugger attach" >&2
    exit 1
  fi
  file=Nekox-$tag-macos-$arch.dmg
  ./scripts/package_dmg.sh "$app" "$out/$file" Nekox
  files+=("$file")
done
cd "$out"
shasum -a 256 "${files[@]}" | tee SHA256SUMS.txt

if [[ $publish ]]; then
  cat > "$work/notes.md" <<EOF
| Mac | Package |
| --- | --- |
| Apple Silicon | \`Nekox-$tag-macos-arm64.dmg\` |
| Intel | \`Nekox-$tag-macos-x86_64.dmg\` |

The app is not notarized by Apple, so macOS refuses to open it the first time. Then go to **System Settings → Privacy & Security** and click **Open Anyway**, or run:

\`\`\`bash
xattr -dr com.apple.quarantine /Applications/Nekox.app
\`\`\`
EOF
  # One after the other: gh sends a file again after a network error, and that ends a parallel upload.
  gh release create "$tag" --repo "$repo" --draft --verify-tag --title "Nekox $tag" \
    --notes-file "$work/notes.md" --generate-notes
  for file in "${files[@]}" SHA256SUMS.txt; do
    gh release upload "$tag" "$file" --repo "$repo" --clobber
  done
  gh release edit "$tag" --repo "$repo" --draft=false
fi
