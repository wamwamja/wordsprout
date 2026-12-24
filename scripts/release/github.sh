#!/usr/bin/env bash
# Export a clean snapshot without exposing the private remote's commit history.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
release="${1:-}"
if [[ $# != 1 || ! ( "$release" == --sync || "$release" =~ ^v[1-9][0-9]{0,2}\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ) ]]; then
  echo "Usage: scripts/release/github.sh --sync | v1.6.4" >&2
  exit 2
fi
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Commit or set aside local changes before exporting HEAD." >&2
  exit 1
fi
url="$(git remote get-url --push github)"
[[ "$url" == https://github.com/*/*.git && "$url" == "$(git remote get-url github)" ]] ||
  { echo "Expected a GitHub HTTPS remote named github" >&2; exit 1; }
github_git() {
  git -c credential.helper= -c 'credential.helper=!gh auth git-credential' "$@"
}
identity="$(gh api user --jq '.login + " " + (.id|tostring)')"
read -r login uid <<<"$identity"
export GIT_AUTHOR_NAME="$login" GIT_COMMITTER_NAME="$login"
export GIT_AUTHOR_EMAIL="$uid+$login@users.noreply.github.com" GIT_COMMITTER_EMAIL="$uid+$login@users.noreply.github.com"
ref=refs/wordsprout/public
last="$(git rev-parse --verify --quiet "$ref" || true)"
remote="$(github_git ls-remote github refs/heads/main | cut -f1)"
if [[ "$last" != "$remote" ]]; then
  echo "GitHub main has changed independently. Reconcile it before publishing." >&2
  exit 1
fi
tree="$(git rev-parse 'HEAD^{tree}')"
if [[ -z "$last" ]]; then
  commit="$(git commit-tree "$tree" -m 'WordSprout public source')"
elif [[ "$tree" == "$(git rev-parse "$last^{tree}")" ]]; then
  commit="$last"
else
  commit="$(git commit-tree "$tree" -p "$last" -m "Update WordSprout source ($release)")"
fi
refs=("$commit:refs/heads/main")
if [[ "$release" != --sync ]]; then
  if [[ -n "$(github_git ls-remote github "refs/tags/$release")" ]]; then
    echo "Tag already published: $release" >&2
    exit 1
  fi
  refs+=("$commit:refs/tags/$release")
fi
github_git push --atomic github "${refs[@]}"
git update-ref "$ref" "$commit" "$last"
