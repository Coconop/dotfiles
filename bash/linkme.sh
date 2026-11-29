#!/bin/bash

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
source ${SCRIPT_DIR}/../sourceme.sh

safe_symlink ${SCRIPT_DIR}/.bashrc ${HOME}/.bashrc
safe_symlink ${SCRIPT_DIR}/.my_bash ${HOME}/.my_bash
safe_symlink ${SCRIPT_DIR}/.scripts ${HOME}/.scripts

# For pro context: not versionned
[ -L "$HOME/.pro_bash" ] && { rm "$HOME/.pro_bash"; mv "$SCRIPT_DIR/.pro_bash" "$HOME/.pro_bash"; }
install -d -m 700 "$HOME/.pro_bash"
touch ${HOME}/.pro_bash/hush.bash
