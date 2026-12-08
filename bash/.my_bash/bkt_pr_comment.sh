#!/usr/bin/env bash
# Post review comments to a PR with bkt.
# Usage: bkt_pr_comment.sh [-n] [COMMENTS_FILE]   (-n = dry run)
# File format:  # PR <id>        (header, required)
#               path:line: text  (\n in text = line break)
set -euo pipefail

dry=0
[[ ${1-} == -n ]] && { dry=1; shift; }
file=${1:-$(git rev-parse --absolute-git-dir)/REVIEW_COMMENTS}
[[ -r $file ]] || { echo "cannot read: $file" >&2; exit 1; }

pr=$(sed -n 's/^# PR \([0-9]\+\)$/\1/p' "$file" | head -n1)
[[ -n $pr ]] || { echo "no '# PR <id>' header in $file" >&2; exit 1; }

fail=0 n=0
while IFS= read -r line || [[ -n $line ]]; do
  [[ -z $line || $line == \#* ]] && continue
  # path:line: text  -> split on the first two colons only
  if [[ ! $line =~ ^([^:]+):([0-9]+):\ ?(.*)$ ]]; then
    echo "skip (bad format): $line" >&2; fail=$((fail + 1)); continue
  fi
  path=${BASH_REMATCH[1]} lnum=${BASH_REMATCH[2]} text=${BASH_REMATCH[3]}
  text=${text//\\n/$'\n'}
  n=$((n + 1))

  cmd=(bkt pr comment "$pr" --text "$text" --file "$path" --to-line "$lnum")
  if ((dry)); then
    printf '%q ' "${cmd[@]}"; echo
  elif ! "${cmd[@]}" </dev/null; then   # </dev/null: don't let bkt eat the loop's stdin
    echo "FAILED: $line" >&2; fail=$((fail + 1))
  fi
done <"$file"

echo "PR $pr: $n comment(s), $fail failure(s)" >&2
((fail == 0))

