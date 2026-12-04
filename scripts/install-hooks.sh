#!/usr/bin/env bash
# `make hooks`: installs the opt-in pre-commit hook, which runs gate 1,
# scripts/pre-commit.sh (`make lint` and a compile of the package and its
# tests), before every commit (docs/ci.md "Gate 1: the code follows the
# rules"). Nothing installs it but this.
#
# It goes where Git looks for the hooks of the repository it is run in (`git
# rev-parse --git-path hooks`, which follows core.hooksPath), and every
# worktree of a clone shares that place, so the hook runs in all of them; in a
# checkout with no scripts/pre-commit.sh, such as an older branch, it does
# nothing. It never replaces a hook it did not write, and running it again
# rewrites its own. To stop it, delete the file it names. InstallHooksTests
# checks it in a scratch repository.
#
# Usage: scripts/install-hooks.sh [--where]   (in the repository to install it in)
#   --where  print the folder it would install the hook in, and install nothing
# Exit: 0 installed, 1 another pre-commit hook is there, 2 not in a Git repository.
set -uo pipefail

MARKER="# Installed by make hooks (scripts/install-hooks.sh)."

hooks="$(git rev-parse --path-format=absolute --git-path hooks 2>/dev/null)" || {
	echo "hooks: not in a Git repository" >&2
	exit 2
}
if [ "${1:-}" = --where ]; then
	echo "$hooks"
	exit 0
fi
[ "$#" -eq 0 ] || {
	echo "usage: scripts/install-hooks.sh [--where]" >&2
	exit 2
}
hook="$hooks/pre-commit"
if [ -e "$hook" ] && ! grep -qxF "$MARKER" "$hook"; then
	echo "hooks: $hook is a pre-commit hook of your own, so it is left as it is; call scripts/pre-commit.sh from it by hand, or move it away and run make hooks again" >&2
	exit 1
fi
mkdir -p "$hooks" || exit 2
cat >"$hook" <<EOF || exit 2
#!/bin/sh
$MARKER
# Gate 1 before each commit (docs/ci.md "Gate 1: the code follows the rules").
# Delete this file to stop it.
[ -x scripts/pre-commit.sh ] || exit 0
exec scripts/pre-commit.sh
EOF
chmod +x "$hook" || exit 2
echo "hooks: installed $hook, which runs scripts/pre-commit.sh before every commit; delete it to stop"
