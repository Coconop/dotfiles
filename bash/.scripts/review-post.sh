#!/usr/bin/env bash
# Post review comments as inline comments in the PR's Diff tab, and replies
# to existing threads; then refresh the threads (review-fetch.sh).
# Bitbucket Data Center REST API only.
#
# Usage: review-post.sh [-n] [COMMENTS_FILE]
#   -n             dry run: print the requests, post nothing
#   COMMENTS_FILE  default: the file currently selected in the nvim plugin
# Env:   see review-lib.sh
#
# File format:  # PR <id>                 (required)
#               # REPO <PROJECT>/<repo>   (optional, else taken from the git remote)
#               path:line: text           new comment (line in the PR version; \n = line break)
#               path:line: @<id> text     reply to thread <id> (path:line is informative)
# A posted line is rewritten as '# posted <comment id> <line>': re-runs skip it.
set -euo pipefail
here=$(dirname "$(readlink -f "$0")")
. "$here/review-lib.sh"
need curl jq

dry=0
[[ ${1-} == -n ]] && { dry=1; shift; }
file=${1:-$(default_file)}
[[ -n $file && -r $file ]] || die "cannot read comments file: '$file'"
read_header "$file"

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

  if [[ $text =~ ^@([0-9]+)\ (.*)$ ]]; then # reply
    body=$(jq -nc --arg t "${BASH_REMATCH[2]}" --argjson p "${BASH_REMATCH[1]}" '{text: $t, parent: {id: $p}}')
  else # new inline comment
    fetch_diff "$path" || { echo "FAILED (diff) l.$ln: $line" >&2; fail=$((fail + 1)); continue; }
    lt=$(line_type "$path" "$lnum")
    [[ -n $lt ]] || { echo "skip (file not in PR diff) l.$ln: $line" >&2; fail=$((fail + 1)); continue; }
    body=$(jq -nc --arg t "$text" --arg p "$path" --argjson l "$lnum" --arg lt "$lt" \
      '{text: $t, anchor: {path: $p, line: $l, lineType: $lt, fileType: "TO", diffType: "EFFECTIVE"}}')
  fi

  if ((dry)); then
    echo "POST $ep/comments $body"
  elif id=$(api POST "$ep/comments" -H 'Content-Type: application/json' --data-binary @- <<<"$body" | jq -r .id); then
    sed -i "${ln}s/^/# posted $id /" "$file" # sed -i writes a new inode: the loop keeps reading the old one
  else
    echo "FAILED l.$ln: $line" >&2; fail=$((fail + 1))
  fi
done <"$file"

echo "PR $pr ($pr_repo): $n comment(s), $fail failure(s)" >&2
((dry || n == 0)) || "$here/review-fetch.sh" "$file" || echo "warning: threads not refreshed" >&2
((fail == 0))
