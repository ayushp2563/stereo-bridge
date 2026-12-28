#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
REMOTE="${1:-origin}"
cd "$ROOT"

if [[ -n "$(git status --porcelain -- website)" ]]; then
    echo "Commit the changes in website/ first." >&2
    exit 1
fi

INDEX="$(mktemp -u)"
trap 'rm -f "$INDEX"' EXIT
export GIT_INDEX_FILE="$INDEX"
git read-tree HEAD:website
git update-index --add --cacheinfo "100644,$(git hash-object -w /dev/null),.nojekyll"
TREE="$(git write-tree)"
unset GIT_INDEX_FILE

PARENT=()
if git ls-remote --exit-code --heads "$REMOTE" gh-pages >/dev/null; then
    git fetch -q "$REMOTE" gh-pages
    if [[ "$(git rev-parse 'FETCH_HEAD^{tree}')" == "$TREE" ]]; then
        echo "gh-pages is already up to date."
        exit 0
    fi
    PARENT=(-p "$(git rev-parse FETCH_HEAD)")
fi

COMMIT="$(git commit-tree "$TREE" ${PARENT[@]+"${PARENT[@]}"} -m "Publish website from $(git rev-parse --short HEAD)")"
git push "$REMOTE" "$COMMIT:refs/heads/gh-pages"
