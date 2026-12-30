#!/usr/bin/env bash
# Puts the committed site on GitHub Pages: site/ of HEAD without its sources, as the only commit of gh-pages.
set -euo pipefail
cd "$(dirname "$0")/.."
remote=${1:-git@github.com:fingergohappy/nekox-macos.git}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
from=$(git rev-parse --short HEAD)
name=$(git config user.name) mail=$(git config user.email)

git archive HEAD site | tar -x -C "$work"
cd "$work/site"
python3 build.py > /dev/null  # stops when the privacy policy has no date
rm -r src build.py publish.sh
touch .nojekyll
git init -q -b gh-pages
git add -A
git -c user.name="$name" -c user.email="$mail" commit -qm "Site of $from"
git push -q --force "$remote" gh-pages
echo "gh-pages is the site of $from"
