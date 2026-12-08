#!/usr/bin/env bash
# Fetch all comment threads of a PR into <COMMENTS_FILE>.threads (JSON Lines,
# one thread per line), for the nvim plugin (:ReviewFile / :ReviewFetch).
# Bitbucket Data Center REST API only.
#
# Usage: review-fetch.sh [COMMENTS_FILE]   (default: the file selected in the nvim plugin)
# Env:   see review-lib.sh
#
# Thread: {id, version, path, line, fileType, orphaned, severity, resolved,
#          author, text, replies: [{depth, author, text}]}   path = null: Overview comment
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/review-lib.sh"
need curl jq

file=${1:-$(default_file)}
[[ -n $file && -r $file ]] || die "cannot read comments file: '$file'"
read_header "$file"

out=$file.threads
paged "$ep/activities?" | jq -sc '
  def ids: .id, (.comments[]? | ids);
  def replies(d): .comments[]? | ({depth: d, author: .author.displayName, text}, replies(d + 1));
  map(select(.action == "COMMENTED")) as $acts
  # a reply shows up both nested in its root and (maybe) as its own activity: keep roots only
  | ([$acts[].comment | .comments[]? | ids | tostring] | map({key: ., value: true}) | from_entries) as $nested
  | [ $acts[]
      | (.comment.anchor // .commentAnchor) as $an
      | .comment | select($nested[.id | tostring] | not)
      | { id, version,
          path: $an.path, line: $an.line, fileType: $an.fileType, orphaned: ($an.orphaned // false),
          severity, resolved: (.state == "RESOLVED" or .threadResolved == true),
          author: .author.displayName, text,
          replies: [replies(1)] } ]
  | unique_by(.id)[]' >"$out.tmp"
mv "$out.tmp" "$out"
echo "PR $pr ($pr_repo): $(wc -l <"$out") thread(s) -> $out" >&2
