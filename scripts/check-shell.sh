#!/usr/bin/env bash
# The shell half of `make lint` (scripts/lint.sh), which CI's lint job runs:
# every shell script in the checkout, tracked or new, that git does not ignore,
# checked by shellcheck at its default severity. A shell script is a file named
# *.sh or one whose first line runs sh or bash, so the harness's
# scripts/e2e/athina-e2e is checked too; a sourced file without a shebang says
# its shell in a `# shellcheck shell=bash` line. A finding is silenced only by
# a `# shellcheck disable=` comment beside it. Ends in one summary line.
#
# Exit: 0 every script passes, 1 a finding, 2 shellcheck is not installed.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2
command -v shellcheck >/dev/null || {
	echo "shell: shellcheck is not installed (brew install shellcheck)" >&2
	exit 2
}

scripts=()
while IFS= read -r -d '' file; do
	[ -f "$file" ] || continue
	case "$file" in
	*.sh) scripts+=("$file") ;;
	*) LC_ALL=C head -n1 "$file" | grep -qE '^#!.*[/ ](ba)?sh( |$)' && scripts+=("$file") ;;
	esac
done < <(git ls-files -z --cached --others --exclude-standard)

shellcheck "${scripts[@]}" >&2 || {
	echo "shell: failed; shellcheck's findings are above" >&2
	exit 1
}
echo "shell: passed, ${#scripts[@]} files"
