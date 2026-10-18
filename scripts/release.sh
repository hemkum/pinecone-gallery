#!/bin/bash
# Publishes the version in Resources/Info.plist:
#   1. tags v<version> and pushes the tag (GitHub Actions builds and attaches the zip)
#   2. waits for that release workflow
#   3. updates the Homebrew cask in hemkum/homebrew-tap with the new checksum
# Needs: gh (logged in), a clean main branch that is already pushed.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="hemkum/pinecone-gallery"
TAP="hemkum/homebrew-tap"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
tag="v$version"
zip="PineconeGallery-$version.zip"

# Git over HTTPS with gh's login, whatever protocol gh or git default to.
ghgit() { git -c credential.helper= -c 'credential.helper=!gh auth git-credential' "$@"; }

if [ -n "$(git status --porcelain)" ]; then echo "Commit your changes first."; exit 1; fi
git fetch --tags --quiet
if ! git rev-parse "$tag" >/dev/null 2>&1; then
    git tag -a "$tag" -m "Pinecone Gallery $version"
fi
ghgit push origin main "$tag"

echo "Waiting for the release build…"
sleep 10
run_id=$(gh run list --repo "$REPO" --workflow release.yml --branch "$tag" --limit 1 --json databaseId --jq '.[0].databaseId')
gh run watch "$run_id" --repo "$REPO" --exit-status

work=$(mktemp -d)
gh release download "$tag" --repo "$REPO" --pattern "$zip" --dir "$work"
sha=$(shasum -a 256 "$work/$zip" | cut -d' ' -f1)
echo "$zip sha256 $sha"

if ! gh repo view "$TAP" >/dev/null 2>&1; then
    gh repo create "$TAP" --public --description "Homebrew tap for Pinecone Gallery"
fi
ghgit clone --quiet "https://github.com/$TAP.git" "$work/tap" 2>/dev/null || git init --quiet "$work/tap"
mkdir -p "$work/tap/Casks"
sed -e "s/\"VERSION\"/\"$version\"/" -e "s/\"SHA256\"/\"$sha\"/" packaging/homebrew/pinecone-gallery.rb \
    > "$work/tap/Casks/pinecone-gallery.rb"
if [ ! -f "$work/tap/README.md" ]; then
    printf '# hemkum/tap\n\nHomebrew tap for [Pinecone Gallery](https://github.com/%s).\n\n```bash\nbrew install --cask hemkum/tap/pinecone-gallery\n```\n' "$REPO" > "$work/tap/README.md"
fi
cd "$work/tap"
git add Casks/pinecone-gallery.rb README.md
git -c user.name="$(git -C "$OLDPWD" config user.name)" -c user.email="$(git -C "$OLDPWD" config user.email)" \
    commit --quiet -m "pinecone-gallery $version"
git branch -M main
git remote get-url origin >/dev/null 2>&1 || git remote add origin "https://github.com/$TAP.git"
ghgit push --quiet origin main
echo "Released $tag. Install with: brew install --cask hemkum/tap/pinecone-gallery"
