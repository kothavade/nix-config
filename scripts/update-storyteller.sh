#!/usr/bin/env bash
# The steps of .github/workflows/update-storyteller.yml. See "Storyteller" in the README.
#
#   check-key        Fail early if the fork wouldn't take a push.
#   prepare [merge]  Find the commit to deploy, and leave it as `candidate` in ./storyteller. With
#                    `merge`, that is the fork's branch plus everything new on upstream's main.
#   publish          Push `candidate` to the fork and lock it here. Runs only once it has been built.
set -euo pipefail

fork=https://gitlab.com/kothavade/storyteller.git
fork_ssh=git@gitlab.com:kothavade/storyteller.git
upstream=https://gitlab.com/storyteller-platform/storyteller.git
branch=nix-native
fix=scripts/storyteller-fix.sh
version_file=machines/eris/storyteller-version

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
src=$root/storyteller
export GIT_LFS_SKIP_SMUDGE=1

fail() {
  echo "::error title=$1::$2"
  exit 1
}

in_src() { git -C "$src" "$@"; }

commit() {
  in_src -c user.name="github-actions[bot]" \
    -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    -c commit.gpgsign=false commit --quiet "$@"
}

# Lets git and git-lfs push with the key in $FORK_KEY.
use_key() {
  local dir
  dir=$(mktemp -d)
  # shellcheck disable=SC2064 # $dir is gone by then.
  trap "rm -r $dir" EXIT
  (umask 077 && printf '%s\n' "$FORK_KEY" >"$dir/key")
  export GIT_SSH_COMMAND="ssh -i $dir/key -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$root/scripts/gitlab-known-hosts"
}

check-key() {
  [ -n "${FORK_KEY:-}" ] || return 0
  use_key
  local dir
  dir=$(mktemp -d)
  git clone --quiet --depth 1 --branch "$branch" --no-checkout "$fork" "$dir"
  git -C "$dir" push --dry-run "$fork_ssh" "HEAD:refs/heads/$branch" ||
    fail "GitLab refused the Storyteller key" "The key in STORYTELLER_FORK_KEY can't push to the fork. Its public half has to be a deploy key there with write permissions; see README.md, \"Storyteller\"."
}

clone() {
  git clone --quiet --single-branch --branch "$branch" "$fork" "$src"
  in_src remote add upstream "$upstream"
  in_src fetch --quiet --tags upstream main
  in_src switch --quiet --create candidate
}

content() { in_src hash-object -- "$1" 2>/dev/null || echo deleted; }

merge() {
  if ! in_src merge-base --is-ancestor upstream/main HEAD; then
    # Conflicts are reported below, unless the fix resolves them.
    in_src -c user.name=x -c user.email=x@localhost merge --no-commit --no-ff upstream/main || true
  fi
  local file conflicts=() unresolved=()
  local -A before=()
  mapfile -t conflicts < <(in_src diff --name-only --diff-filter=U)
  for file in "${conflicts[@]}"; do before[$file]=$(content "$file"); done
  if [ -f "$root/$fix" ]; then
    echo "Applying $fix"
    (cd "$src" && bash "$root/$fix") || fail "Storyteller fix failed" "$fix exited with an error."
  fi
  for file in "${conflicts[@]}"; do
    # Resolved by the fix if it changed the file and left no conflict markers.
    if [ "$(content "$file")" != "${before[$file]}" ] &&
      ! grep -qsE '^(<<<<<<<|>>>>>>>) ' "$src/$file"; then
      continue
    fi
    case $file in
      .gitlab-ci.yml | .gitlab/* | applications/docs/*)
        # Not worth stopping for: the packages don't contain these, and the fork doesn't use them.
        echo "Taking upstream's $file"
        in_src restore --source upstream/main --staged --worktree -- "$file" 2>/dev/null ||
          in_src rm --quiet --force --ignore-unmatch -- "$file"
        ;;
      *) unresolved+=("$file") ;;
    esac
  done
  if [ "${#unresolved[@]}" -gt 0 ]; then
    fail "Storyteller merge conflict" "Upstream's main conflicts with $branch in: ${unresolved[*]}. Nothing was changed or deployed. README.md, \"Storyteller\", says how to resolve it."
  fi
  in_src add --all
  if [ -f "$(in_src rev-parse --path-format=absolute --git-path MERGE_HEAD)" ]; then
    commit -m "Merge upstream main ($(in_src rev-parse --short upstream/main)) into $branch"
  elif ! in_src diff --cached --quiet; then
    commit -m "Fix the Nix build"
  fi

  if [ "$(in_src rev-parse HEAD)" != "$(in_src rev-parse "origin/$branch")" ]; then
    echo "Updating the Nix hashes"
    (cd "$src" && bash nix/update.sh) ||
      fail "Storyteller hash update failed" "nix/update.sh failed on the merged source. Nothing was changed or deployed."
    in_src diff --quiet || commit --all -m "Update Nix hashes"
  fi
}

prepare() {
  clone
  if [ "${1:-}" = merge ]; then merge; fi

  local candidate locked
  candidate=$(in_src rev-parse HEAD)
  locked=$(jq -r .nodes.storyteller.locked.rev "$root/flake.lock")
  if [ "$candidate" = "$locked" ]; then
    echo "Storyteller is already current."
    echo "changed=false" >>"$GITHUB_OUTPUT"
    return
  fi
  in_src log --oneline --no-merges "$locked..candidate" 2>/dev/null || true
  echo "changed=true" >>"$GITHUB_OUTPUT"
  if [ "$candidate" != "$(in_src rev-parse "origin/$branch")" ]; then
    in_src bundle create --quiet "$root/storyteller.bundle" candidate --not "origin/$branch"
    echo "bundle=true" >>"$GITHUB_OUTPUT"
  fi
}

# GitLab refuses commits whose LFS files it doesn't have, so copy the ones new to the fork.
push_lfs() {
  local blob oids=()
  while read -r blob; do
    if in_src cat-file blob "$blob" | grep -qa '^version https://git-lfs'; then
      in_src cat-file blob "$blob" |
        GIT_LFS_SKIP_SMUDGE=0 in_src -c lfs.url="$upstream/info/lfs" lfs smudge >/dev/null
      oids+=("$(in_src cat-file blob "$blob" | sed -n 's/^oid sha256://p')")
    fi
  done < <(
    in_src rev-list --objects "origin/$branch..candidate" | cut -d' ' -f1 |
      in_src cat-file --batch-check='%(objecttype) %(objectsize) %(objectname)' |
      awk '$1 == "blob" && $2 < 200 { print $3 }'
  )
  echo "New LFS files: ${#oids[@]}"
  if [ "${#oids[@]}" -gt 0 ]; then in_src lfs push --object-id fork "${oids[@]}"; fi
}

publish() {
  use_key
  clone
  if [ -f "$root/storyteller.bundle" ]; then
    in_src fetch --quiet "$root/storyteller.bundle" candidate
    in_src reset --quiet --hard FETCH_HEAD
    in_src remote add fork "$fork_ssh"
    push_lfs
    # Never forced: older flake.lock commits have to stay fetchable for a rollback.
    in_src push --push-option=ci.skip fork "candidate:refs/heads/$branch" ||
      fail "Couldn't update the Storyteller fork" "The build passed, but GitLab refused the push to $branch. Nothing was deployed."
  fi

  cd "$root"
  nix flake update storyteller
  [ "$(jq -r .nodes.storyteller.locked.rev flake.lock)" = "$(in_src rev-parse candidate)" ] ||
    fail "Storyteller moved" "$branch changed while it was being built. The next run picks it up."
  # The release that it is based on, which the app shows as its version. Not a nightly one: the app
  # takes those for newer than any beta, and would never show the changes in the next one.
  in_src describe --tags --abbrev=0 --match 'web-v*' --exclude '*-nightly.*' candidate >"$version_file"
  git rm --quiet --ignore-unmatch "$fix"
}

"$@"
