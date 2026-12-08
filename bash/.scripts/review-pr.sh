#!/usr/bin/env bash
# Pick an open PR of this repo (you = author or reviewer) with fzf, check it
# out in a temporary worktree, select its comments file for the nvim plugin,
# fetch existing comment threads, then open nvim with the changed files
# (vs merge-base) in the quickfix list.
# Bitbucket Data Center REST API only.
#
# Usage: review-pr.sh [PR_ID]      (run from inside a clone of the repo)
# Env:   see review-lib.sh, plus (optional)
#        REVIEW_TMP  parent dir of the worktrees (default: $TMPDIR or /tmp)
set -euo pipefail
here=$(dirname "$(readlink -f "$0")")
. "$here/review-lib.sh"
need curl jq fzf git nvim
remote=${BB_REMOTE:-origin}

top=$(git rev-parse --show-toplevel) || die 'not in a git repo'
IFS=/ read -r proj repo <<<"$(remote_repo "$top")"

# --- 1. PRs where I am author or reviewer, in this repo
# id <TAB> from ref <TAB> to ref <TAB> head sha <TAB> author <TAB> title
list_prs() {
  for role in AUTHOR REVIEWER; do paged "/dashboard/pull-requests?state=OPEN&role=$role"; done |
    jq -r --arg p "$proj" --arg r "$repo" '
      select((.toRef.repository.project.key | ascii_downcase) == ($p | ascii_downcase)
             and .toRef.repository.slug == $r)
      | [.id, .fromRef.id, .toRef.id, .fromRef.latestCommit, .author.user.displayName, .title] | @tsv'
}

prs=$(list_prs)
[[ -n $prs ]] || die "no open PR for you in $proj/$repo"
if [[ -n ${1-} ]]; then
  line=$(awk -F'\t' -v id="$1" '$1 == id' <<<"$prs")
  [[ -n $line ]] || die "PR $1: not found, or you are neither author nor reviewer"
else
  line=$(fzf --delimiter='\t' --with-nth=1,5,6 --header='PR  author  title' <<<"$prs") \
    || die 'no PR selected'
fi
IFS=$'\t' read -r id from to head _ title <<<"$line"
echo "PR $id: ${from#refs/heads/} -> ${to#refs/heads/}  ($title)" >&2

# --- 2. fetch both sides, (re)create the worktree, detached at the PR head
git -C "$top" fetch -q "$remote" "+$from:refs/review/$id/from" "+$to:refs/review/$id/to"
[[ $(git -C "$top" rev-parse "refs/review/$id/from") == "$head" ]] \
  || echo "warning: fetched head differs from the PR's latest commit $head" >&2

wt=${REVIEW_TMP:-${TMPDIR:-/tmp}}/review-$repo-pr$id
git -C "$top" worktree prune   # forget worktrees whose dir vanished (/tmp wiped)
if [[ -d $wt ]]; then
  git -C "$wt" diff --quiet HEAD || die "worktree $wt has local changes"
  git -C "$wt" checkout -q --detach "refs/review/$id/from"
else
  git -C "$top" worktree add -q --detach "$wt" "refs/review/$id/from"
fi
cd "$wt"
base=$(git merge-base "refs/review/$id/to" HEAD)

# --- 3. comments file (outside /tmp: survives reboot), handed to the nvim plugin below
cf=${XDG_STATE_HOME:-$HOME/.local/state}/review/$proj-$repo-pr$id
mkdir -p "${cf%/*}"
[[ -e $cf ]] || printf '# PR %s\n# REPO %s/%s\n' "$id" "$proj" "$repo" >"$cf"
echo "comments: $cf" >&2
"$here/review-fetch.sh" "$cf" || echo "warning: could not fetch existing comments" >&2

# --- 4. review in nvim: changed files in the quickfix list, <leader>rd toggles the diff
echo "worktree: $wt" >&2
echo "post with: review-post.sh '$cf'" >&2
exec nvim -c "ReviewFile $cf" -c "ReviewFiles $base"
