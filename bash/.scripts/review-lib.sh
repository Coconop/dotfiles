# shellcheck shell=bash
# Shared helpers for review-*.sh (Bitbucket Data Center REST API). Sourced, not run.
# Env (required): BB_URL    base URL, e.g. https://bitbucket.example.com
#                 BB_TOKEN  personal access token (Repository read)
# Env (optional): BB_REMOTE git remote of the repo (default: origin)

die() { echo "${0##*/}: $*" >&2; exit 1; }

need() { # cmd...   (+ the env every script needs)
  local c v
  for c; do command -v "$c" >/dev/null || die "missing command: $c"; done
  for v in BB_URL BB_TOKEN; do [[ -n ${!v-} ]] || die "missing env: $v"; done
}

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

remote_repo() { # [DIR]  -> PROJ/repo, from …/PROJ/repo(.git) remote URL
  local url
  url=$(git -C "${1:-.}" remote get-url "${BB_REMOTE:-origin}") || return 1
  url=${url%.git}
  local repo=${url##*/}; url=${url%/*}
  echo "${url##*/}/$repo"
}

read_header() { # COMMENTS_FILE  -> sets pr, pr_repo, ep
  pr=$(sed -n 's/^# PR \([0-9]\+\)$/\1/p' "$1" | head -n1)
  [[ -n $pr ]] || die "no '# PR <id>' header in $1"
  pr_repo=$(sed -n 's/^# REPO \([^/ ]\+\/[^/ ]\+\)$/\1/p' "$1" | head -n1)
  [[ -n $pr_repo ]] || pr_repo=$(remote_repo) || die "no '# REPO' header and no git remote"
  ep=/projects/${pr_repo%/*}/repos/${pr_repo#*/}/pull-requests/$pr
}

default_file() { # the comments file currently selected in the nvim plugin
  cat "${XDG_STATE_HOME:-$HOME/.local/state}/nvim/review-notes-file" 2>/dev/null || true
}
