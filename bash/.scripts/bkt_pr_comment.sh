#!/usr/bin/env bash
# Post review comments as inline comments in the PR's Diff tab.
# Bitbucket Data Center REST API only.
#
# Usage: bkt_pr_comment.sh [-n] [COMMENTS_FILE]
#   -n             dry run: print the requests, post nothing
#   COMMENTS_FILE  default: the file currently selected in the nvim plugin
# Env (required): BB_URL, BB_TOKEN  (see bkt_pr_review.sh)
# Env (optional): BB_REMOTE (default: origin), used only if there is no '# REPO' header
#
# File format:  # PR <id>                 (required)
#               # REPO <PROJECT>/<repo>   (optional, else taken from the git remote)
#               path:line: text           (line in the PR version; \n = line break)
# A posted line is rewritten as '# posted <comment id> <line>': re-runs skip it.
set -euo pipefail

die() { echo "bkt_pr_comment: $*" >&2; exit 1; }
for c in curl jq; do command -v "$c" >/dev/null || die "missing command: $c"; done
for v in BB_URL BB_TOKEN; do [[ -n ${!v-} ]] || die "missing env: $v"; done

api() { # METHOD PATH [curl args...]   (token never in argv nor on disk)
  local m=$1 p=$2; shift 2
  curl -sS --fail-with-body -X "$m" -H 'Accept: application/json' \
    -K <(printf 'header = "Authorization: Bearer %s"\n' "$BB_TOKEN") \
    "$@" "${BB_URL%/}/rest/api/1.0$p"
}

dry=0
[[ ${1-} == -n ]] && { dry=1; shift; }
state=${XDG_STATE_HOME:-$HOME/.local/state}/nvim/review-notes-file
file=${1:-$(cat "$state" 2>/dev/null || true)}
[[ -n $file && -r $file ]] || die "cannot read comments file: '${file}'"

pr=$(sed -n 's/^# PR \([0-9]\+\)$/\1/p' "$file" | head -n1)
[[ -n $pr ]] || die "no '# PR <id>' header in $file"
pr_repo=$(sed -n 's/^# REPO \([^/ ]\+\/[^/ ]\+\)$/\1/p' "$file" | head -n1)
if [[ -z $pr_repo ]]; then
  url=$(git remote get-url "${BB_REMOTE:-origin}") || die "no '# REPO' header and no git remote"
  url=${url%.git}; pr_repo=${url%/*}; pr_repo=${pr_repo##*/}/${url##*/}
fi
ep=/projects/${pr_repo%/*}/repos/${pr_repo#*/}/pull-requests/$pr

# Per-file PR diff, cached (called in the main shell, not in $(…), so the cache sticks)
declare -A diffs
fetch_diff() { # path
  [[ -n ${diffs[$1]+x} ]] && return
  local enc
  enc=$(jq -rn --arg p "$1" '$p | split("/") | map(@uri) | join("/")')
  diffs[$1]=$(api GET "$ep/diff/$enc?contextLines=0&withComments=false")
}
# ADDED or CONTEXT, from the PR's own (effective) diff; empty = file not in the diff
line_type() { # path line
  jq -r --argjson l "$2" '
    if (.diffs | length) == 0 then empty
    elif any(.diffs[].hunks[]?.segments[] | select(.type == "ADDED") | .lines[]; .destination == $l)
    then "ADDED" else "CONTEXT" end' <<<"${diffs[$1]}"
}

fail=0 n=0 ln=0
while IFS= read -r line || [[ -n $line ]]; do
  ln=$((ln + 1))
  [[ -z $line || $line == \#* ]] && continue
  if [[ ! $line =~ ^([^:]+):([0-9]+):\ ?(.*)$ ]]; then
    echo "skip (bad format) l.$ln: $line" >&2; fail=$((fail + 1)); continue
  fi
  path=${BASH_REMATCH[1]} lnum=${BASH_REMATCH[2]} text=${BASH_REMATCH[3]//\\n/$'\n'}
  n=$((n + 1))

  fetch_diff "$path" || { echo "FAILED (diff) l.$ln: $line" >&2; fail=$((fail + 1)); continue; }
  lt=$(line_type "$path" "$lnum")
  [[ -n $lt ]] || { echo "skip (file not in PR diff) l.$ln: $line" >&2; fail=$((fail + 1)); continue; }
  body=$(jq -nc --arg t "$text" --arg p "$path" --argjson l "$lnum" --arg lt "$lt" \
    '{text: $t, anchor: {path: $p, line: $l, lineType: $lt, fileType: "TO", diffType: "EFFECTIVE"}}')

  if ((dry)); then
    echo "POST $ep/comments $body"
  elif id=$(api POST "$ep/comments" -H 'Content-Type: application/json' --data-binary @- <<<"$body" | jq -r .id); then
    sed -i "${ln}s/^/# posted $id /" "$file"   # sed -i writes a new inode: the loop keeps reading the old one
  else
    echo "FAILED l.$ln: $line" >&2; fail=$((fail + 1))
  fi
done <"$file"

echo "PR $pr ($pr_repo): $n comment(s), $fail failure(s)" >&2
((fail == 0))
