#!/usr/bin/env bash
#
# hist_git_cleanup.sh - Align an existing clone with the rewritten history
#
# Run this on every machine that cloned the repo BEFORE the history rewrite
# (git filter-repo + force push). It:
#   1. refuses to run on a dirty tree, extra worktrees, or if the remote is
#      not rewritten yet
#   2. saves local work that was never pushed (commits, stashes) as patches
#   3. resets 'main' to the new origin/main, drops stale branches/tags/stashes
#   4. purges old objects (reflog + gc) so the old identities are really gone
#   5. checks that only the allowed identity remains and audits the global
#      git identity setup
#
# Ignored/untracked files (local configs, nvim undo, ...) are NEVER touched.
#
# Usage: hist_git_cleanup.sh [-y] [repo_path ...]   (default: current repo)
#   -y  do not ask for confirmation
#
# NOTE: on purpose, this script contains no leaked identity. It only knows
# the ALLOWED one: anything else is reported as a leak.

set -euo pipefail

ALLOWED_EMAIL="9349239+Coconop@users.noreply.github.com"
REMOTE_PATTERN="${REMOTE_PATTERN:-github\.com[:/]Coconop/dotfiles(\.git)?$}"
BRANCH="main"

Red='\033[0;31m'; Gre='\033[0;32m'; Yel='\033[0;33m'; Cya='\033[0;36m'; None='\033[0m'
info() { echo -e "${Cya}==> $*${None}"; }
ok()   { echo -e "${Gre}  ✓ $*${None}"; }
warn() { echo -e "${Yel}  ! $*${None}"; }
die()  { echo -e "${Red}  ✗ $*${None}" >&2; exit 1; }   # runs in a subshell

ASSUME_YES=0
confirm() {
    [ "$ASSUME_YES" -eq 1 ] && return 0
    local r
    read -rp "$(echo -e "${Yel}$1 (y/N): ${None}")" r
    [[ "$r" =~ ^[Yy] ]]
}

# Print every identity (author + committer) not matching ALLOWED_EMAIL
# found in the given revisions. Empty output == clean.
leaked_identities() {
    git log --format='%ae%n%ce' "$@" 2>/dev/null \
        | grep -vxF "$ALLOWED_EMAIL" | sort -u || true
}

clean_repo() {
    local repo="$1"
    info "Repository: $repo"
    cd "$repo" || die "cannot cd to $repo"

    # --- 1. Sanity checks --------------------------------------------------
    git rev-parse --is-inside-work-tree >/dev/null 2>&1 \
        || die "not a git work tree"
    local url
    url="$(git remote get-url origin 2>/dev/null)" || die "no 'origin' remote"
    [[ "$url" =~ $REMOTE_PATTERN ]] || die "origin is '$url', not the dotfiles repo"

    [ -z "$(git status --porcelain --untracked-files=no)" ] \
        || die "uncommitted changes to tracked files: commit or stash them first"
    [ "$(git worktree list | wc -l)" -eq 1 ] \
        || die "extra worktrees exist (git worktree list): remove them first"

    # Remember the OLD remote head to compute what was never pushed
    local old_remote=""
    old_remote="$(git rev-parse -q --verify "refs/remotes/origin/$BRANCH")" || true

    # --- 2. Fetch rewritten history ----------------------------------------
    info "Fetching rewritten history..."
    git fetch origin --prune --prune-tags --quiet
    git rev-parse -q --verify "refs/remotes/origin/$BRANCH" >/dev/null \
        || die "origin/$BRANCH not found"

    if [ -n "$(leaked_identities "origin/$BRANCH")" ]; then
        die "origin/$BRANCH still contains foreign identities: was the rewrite force-pushed?"
    fi
    ok "origin/$BRANCH is clean"

    if [ -z "$(leaked_identities --all --reflog)" ] \
        && git merge-base --is-ancestor "$BRANCH" "origin/$BRANCH" 2>/dev/null; then
        ok "Local clone already clean, nothing to do"
        return 0
    fi

    # --- 3. Save never-pushed work as patches (history independent) --------
    local backup_dir
    backup_dir="${HOME}/dotfiles-cleanup-$(date +%Y%m%d_%H%M%S)"
    local saved=0 b n i
    # Patches may contain work content: private backup dir
    mkdir -m 700 "$backup_dir"

    while read -r b; do
        if [ -n "$old_remote" ]; then
            n="$(git rev-list --count "$old_remote..$b")"
        else
            n="$(git rev-list --count "$b" --not "origin/$BRANCH")"
        fi
        if [ "$n" -gt 0 ]; then
            mkdir -p "$backup_dir/branches/$b"
            git format-patch -q -o "$backup_dir/branches/$b" \
                "${old_remote:-origin/$BRANCH}..$b"
            warn "branch '$b': $n unpushed commit(s) saved"
            saved=1
        fi
    done < <(git for-each-ref --format='%(refname:short)' refs/heads/)

    n="$(git stash list | wc -l)"
    if [ "$n" -gt 0 ]; then
        mkdir -p "$backup_dir/stashes"
        for ((i = 0; i < n; i++)); do
            git stash show -p --include-untracked "stash@{$i}" \
                > "$backup_dir/stashes/stash_$i.patch" 2>/dev/null \
                || git stash show -p "stash@{$i}" > "$backup_dir/stashes/stash_$i.patch"
        done
        warn "$n stash(es) saved"
        saved=1
    fi

    if [ "$saved" -eq 1 ]; then warn "Backup: $backup_dir"; else rmdir "$backup_dir"; fi

    # --- 4. Reset to the new history ---------------------------------------
    echo "  This will:"
    echo "    - reset '$BRANCH' to origin/$BRANCH"
    echo "    - delete every other local branch and all stashes"
    echo "    - purge reflog and unreachable objects"
    confirm "  Proceed on $repo?" || { warn "Skipped"; return 0; }

    git checkout -q -B "$BRANCH" "origin/$BRANCH"
    git reset -q --hard "origin/$BRANCH"
    git branch -q --set-upstream-to="origin/$BRANCH" "$BRANCH"

    while read -r b; do
        [ "$b" = "$BRANCH" ] || git branch -q -D "$b"
    done < <(git for-each-ref --format='%(refname:short)' refs/heads/)
    git stash clear
    # Leftovers of a filter-repo/filter-branch run, if any
    git for-each-ref --format='%(refname)' refs/original/ refs/replace/ \
        | xargs -r -n1 git update-ref -d

    # --- 5. Purge old objects ----------------------------------------------
    info "Purging old objects..."
    git reflog expire --expire=now --expire-unreachable=now --all
    git gc --quiet --prune=now

    # --- 6. Verify ---------------------------------------------------------
    local leaks
    leaks="$(leaked_identities --all --reflog)"
    if [ -n "$leaks" ]; then
        die "foreign identities still reachable:\n$leaks"
    fi
    ok "Only <$ALLOWED_EMAIL> remains in this clone"

    if [ "$saved" -eq 1 ]; then
        warn "Re-apply saved work (check authors BEFORE pushing!):"
        warn "  git am $backup_dir/branches/<branch>/*.patch"
        warn "  git apply $backup_dir/stashes/stash_N.patch"
        warn "  fix author: git rebase origin/$BRANCH --exec 'git commit --amend --no-edit --reset-author'"
    fi
}

audit_global_identity() {
    info "Global git identity audit"
    local email
    email="$(git config --global user.email || true)"
    if [ -n "$email" ] && [ "$email" != "$ALLOWED_EMAIL" ]; then
        warn "global user.email is set to a non-public identity: it WILL leak in any"
        warn "repo without a local identity. Recommended:"
        warn "  git config --global --unset user.email"
        warn "  git config --global --unset user.name"
        warn "  + includeIf rules (see ~/.gitconfig)"
    else
        ok "no risky global user.email"
    fi
    if [ "$(git config --global --bool user.useConfigOnly || true)" = "true" ]; then
        ok "user.useConfigOnly = true"
    else
        warn "user.useConfigOnly is not set. Recommended:"
        warn "  git config --global user.useConfigOnly true"
    fi
}

main() {
    while getopts 'yh' opt; do
        case "$opt" in
            y) ASSUME_YES=1 ;;
            h) sed -n '3,23p' "$0"; exit 0 ;;
            *) exit 2 ;;
        esac
    done
    shift $((OPTIND - 1))

    [ $# -gt 0 ] || set -- "$(git rev-parse --show-toplevel 2>/dev/null || echo .)"

    local repo rc=0
    for repo in "$@"; do
        # Subshell: a failure (exit) only aborts this repo. 'set -e' is
        # re-enabled inside because it is ignored in '||' contexts.
        set +e
        ( set -e; clean_repo "$(realpath "$repo")" )
        # shellcheck disable=SC2181
        [ $? -eq 0 ] || rc=1
        set -e
        echo
    done
    audit_global_identity
    exit "$rc"
}

# Wrapped in main + exit: bash parses the whole function before running it,
# so the script survives being rewritten by its own 'git reset --hard'.
main "$@"
# shellcheck disable=SC2317
exit
