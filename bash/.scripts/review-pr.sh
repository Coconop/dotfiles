#!/usr/bin/env bash
# Pick an open PR of this repo (you = author or reviewer) with fzf, check it
# out in a temporary worktree, select its comments file for the nvim plugin,
# then open nvim with the changed files (vs merge-base) in the quickfix list.
# Bitbucket Data Center REST API only.
#
# Usage: bkt_pr_review.sh [PR_ID]      (run from inside a clone of the repo)
# Env (required): BB_URL    base URL, e.g. https://bitbucket.example.com
#                 BB_TOKEN  personal access token (Repository read)
# Env (optional): BB_REMOTE   git remote of the repo         (default: origin)
#                 REVIEW_TMP  parent dir of the worktrees    (default: $TMPDIR or /tmp)
set -euo pipefail

die() { echo "bkt_pr_review: $*" >&2; exit 1; }
for c in curl jq fzf git nvim; do command -v "$c" >/dev/null || die "missing command: $c"; done
for v in BB_URL BB_TOKEN; do [[ -n ${!v-} ]] || die "missing env: $v"; done
remote=${BB_REMOTE:-origin}

# Token goes through a config on a pipe: never in argv (ps) nor on disk
api() { # METHOD PATH [curl args...]
  local m=$1 p=$2; shift 2
  curl -sS --fail-with-body -X "$m" -H 'Accept: application/json' \
    -K <(printf 'header = "Authorization: Bearer %s"\n' "$BB_TOKEN") \
    "$@" "${BB_URL%/}/rest/api/1.0$p"
}
paged() { # PATH?query  -> one JSON value per line
  local start=0 page
  while :; do
    page=$(api GET "$1&limit=100&start=$start")
    jq -c '.values[]' <<<"$page"
    [[ $(jq -r .isLastPage <<<"$page") == true ]] && break
    start=$(jq -r .nextPageStart <<<"$page")
  done
}

top=$(git rev-parse --show-toplevel) || die 'not in a git repo'
url=$(git -C "$top" remote get-url "$remote")
url=${url%.git}; repo=${url##*/}; url=${url%/*}; proj=${url##*/}   # …/PROJ/repo(.git)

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

# --- 3. comments file (outside /tmp: survives reboot); make the nvim plugin use it
cf=${XDG_STATE_HOME:-$HOME/.local/state}/review/$proj-$repo-pr$id
mkdir -p "${cf%/*}"
[[ -e $cf ]] || printf '# PR %s\n# REPO %s/%s\n' "$id" "$proj" "$repo" >"$cf"
state=${XDG_STATE_HOME:-$HOME/.local/state}/nvim/review-notes-file
mkdir -p "${state%/*}" && printf '%s\n' "$cf" >"$state"
echo "comments: $cf" >&2

# --- 4. review in nvim: changed files in the quickfix list, <leader>rd toggles the diff
echo "worktree: $wt" >&2
echo "post with: bkt_pr_comment.sh '$cf'" >&2
exec nvim -c "ReviewFiles $base"
