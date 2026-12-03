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
RELEASE_NAME="hemkum"
RELEASE_EMAIL="25156367+hemkum@users.noreply.github.com"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
tag="v$version"
zip="PineconeGallery-$version.zip"

# Git over HTTPS with gh's login, whatever protocol gh or git default to.
ghgit() { git -c credential.helper= -c 'credential.helper=!gh auth git-credential' "$@"; }

# Public tags and cask commits use the project identity.
public_git() {
    GIT_AUTHOR_NAME="$RELEASE_NAME" GIT_AUTHOR_EMAIL="$RELEASE_EMAIL" \
        GIT_COMMITTER_NAME="$RELEASE_NAME" GIT_COMMITTER_EMAIL="$RELEASE_EMAIL" git "$@"
}

if [ "$(git branch --show-current)" != main ] || [ -n "$(git status --porcelain)" ]; then
    echo "Release from a clean main branch."
    exit 1
fi
ghgit fetch --tags --quiet origin main
if [ "$(git rev-parse HEAD)" != "$(git rev-parse refs/remotes/origin/main)" ]; then
    echo "Push main before tagging the release."
    exit 1
fi
if git rev-parse "refs/tags/$tag" >/dev/null 2>&1; then
    if [ "$(git rev-parse "refs/tags/$tag^{}")" != "$(git rev-parse HEAD)" ]; then
        echo "The existing $tag tag points to a different commit."
        exit 1
    fi
else
    public_git tag -a "$tag" -m "Pinecone Gallery $version"
fi
ghgit push origin "refs/tags/$tag"

echo "Waiting for the release build…"
sleep 10
run_id=$(gh run list --repo "$REPO" --workflow release.yml --branch "$tag" --limit 1 --json databaseId --jq '.[0].databaseId')
gh run watch "$run_id" --repo "$REPO" --exit-status

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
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
if ! git diff --cached --quiet; then
    public_git commit --quiet -m "pinecone-gallery $version"
fi
git branch -M main
git remote get-url origin >/dev/null 2>&1 || git remote add origin "https://github.com/$TAP.git"
ghgit push --quiet origin main
echo "Released $tag. Install with: brew install --cask hemkum/tap/pinecone-gallery"
