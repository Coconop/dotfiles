#!/usr/bin/bash

# Assume all repos are cloned under same folder
export GIT_REPOS="$HOME/git"
# Assume all worktrees are created under same folder
export WORKTREES="$GIT_REPOS/wt"

function wt() {
    # Ensure we have fzf
    command -v fzf >/dev/null || { echo "fzf required" >&2; return 1; }

    # Get repository for worktree creation
    local from=$(ls "$GIT_REPOS" |\
        fzf --header="Select repository to create worktree from" --prompt="repo>") \
        || return 2
    from="$GIT_REPOS/$from"

    # Need to fetch to ensure last created branch is visible
    echo "Moving to $from"
    cd "$from"
    echo "Updating..."
    git fetch --all

    # Get branch for worktree (strip 'origin/')
    echo "Creating "
    local branch=$(git for-each-ref --format='%(refname:strip=3)' refs/remotes/origin |\
        fzf --header="Select branch to switch on" --prompt="branch>") \
        || return 3

    # Choose a (valid) name for the worktree
    while read -rp "Worktree name: " name && [[ ! "$name" =~ ^[A-Za-z0-9._-]+$ ]]; do
        echo "Invalid chars. Please use alphanum and '.'/'_'/'-'" >&2
    done
    [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] || return 4
    echo "Creating worktree..."
    git worktree add "$WORKTREES/$name" "$branch" || return 5
    echo "Moving to $WORKTREES/$name"
    cd "$WORKTREES/$name" || return 6
    echo "Switching to $branch"
    git switch "$branch" || return 7
    echo "Done"
}
