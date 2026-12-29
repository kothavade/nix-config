#!/usr/bin/env bash
# Temporary, to be dropped before this branch is merged.
#
# Rebases kothavade/storyteller's nix-native branch onto a fixed upstream commit, updates the hash
# that this changes, and pushes the result if it is exactly the commit that was tested.
# Needs a machine that can push to GitLab: push-fork.sh [--dry-run]
set -euo pipefail

old_head=a679b40f80dbd4640975470916a28409519a2ee1
old_base=64f34fcf0
new_base=8cb590378
expected=324a8ff23d5a848e29bfe2fa886d60ec6c645e4a

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git clone --quiet --filter=blob:none --no-checkout https://gitlab.com/kothavade/storyteller.git "$work/st"
cd "$work/st"
export GIT_LFS_SKIP_SMUDGE=1
git fetch --quiet https://gitlab.com/storyteller-platform/storyteller.git main
export GIT_AUTHOR_NAME='Ved Kothavade' GIT_AUTHOR_EMAIL=ved@kothavade.com
export GIT_COMMITTER_NAME=$GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL=$GIT_AUTHOR_EMAIL
git checkout --quiet -B nix-native "$old_head"
git -c commit.gpgSign=false rebase --quiet --committer-date-is-author-date --onto "$new_base" "$old_base"
sed 's|sha256-cmRiSheda+keyU47q9mcXavg41JhTaoaFrKaEX9n3d8=|sha256-BnpUVuYzafIET+sTTcsc0785UbeLVuKWtVZbUfTH/Cw=|' nix/workspace.nix >"$work/workspace.nix"
cat "$work/workspace.nix" >nix/workspace.nix
GIT_AUTHOR_DATE='2026-12-29T03:30:00+0000' GIT_COMMITTER_DATE='2026-12-29T03:30:00+0000' \
  git -c commit.gpgSign=false commit --quiet -am 'Update Nix hashes'

actual=$(git rev-parse HEAD)
if [ "$actual" != "$expected" ]; then
  echo "Got $actual instead of the tested $expected; not pushing." >&2
  exit 1
fi
echo "Rebuilt the tested commit $actual"
if [ "${1:-}" = --dry-run ]; then
  exit 0
fi
# Only replaces the branch if it is still where it was.
git push --force-with-lease="nix-native:$old_head" git@gitlab.com:kothavade/storyteller.git nix-native
