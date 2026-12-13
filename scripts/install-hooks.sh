#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if git config --get core.hooksPath >/dev/null; then
    echo 'Custom core.hooksPath configured; integrate scripts/pre-push manually.' >&2
    exit 1
fi
hook=$(git rev-parse --git-path hooks/pre-push)
source_hook="$PWD/scripts/pre-push"
[[ -x "$source_hook" ]]
if [[ -L "$hook" && $(readlink "$hook") == "$source_hook" ]]; then exit 0; fi
if [[ -e "$hook" || -L "$hook" ]]; then
    echo "Refusing to overwrite $hook" >&2
    exit 1
fi
mkdir -p "$(dirname "$hook")"
ln -s "$source_hook" "$hook"
echo "Installed $hook -> $source_hook"
