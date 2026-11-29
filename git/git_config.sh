#!/bin/bash

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
source "${SCRIPT_DIR}"/../sourceme.sh

safe_symlink "${SCRIPT_DIR}"/.gitignore_global "${HOME}"/.gitignore_global

echo -e "${Cya}Setting up global git config${None}"
git config --global core.editor "nvim"
git config --global core.autocrlf input
git config --global merge.tool "nvimdiff"
git config --global merge.conflictStyle "merge"
git config --global core.excludesFile "${HOME}/.gitignore_global"
git config --global user.useConfigOnly true

echo -e ${Cya}"Setting up local git config${None}"
# Hey that's me :)
git config --local user.name "Coconop"
# I'm anonymous!
git config --local user.email "9349239+Coconop@users.noreply.github.com"
# Annoying, nothing sensitive here
git config --local commit.gpgsign false
# We don't care about line endings
git config --local core.safecrlf false


if ask_for_confirmation "pass is installed and PAT added under git/github/coconop ?"; then
    git config --local credential.username "coconop"
    git config --local --replace-all credential.https://github.com.helper ''   # resets the inherited helpers
    # Prevent storing from global helper
    git config --local --add credential.https://github.com.helper '!f() { [ "$1" = get ] || exit 0; echo username=coconop; echo "password=$(pass git/github/coconop)"; }; f'
fi

