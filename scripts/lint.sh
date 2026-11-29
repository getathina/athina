#!/usr/bin/env bash
# `make lint`, which CI's lint job runs as it stands: the Swift style check
# (scripts/swift-format.sh lint), every relative link and anchor in the
# Markdown (scripts/check-links.swift) and then shellcheck over every shell
# script (scripts/check-shell.sh). Each runs after a failure of the one before,
# so every finding is reported at once. Ends in one summary line; a
# failing check prints its own findings and summary instead.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2
status=0
style="$(scripts/swift-format.sh lint)" || status=1
links="$(scripts/check-links.swift)" || status=1
shell="$(scripts/check-shell.sh)" || status=1
[ "$status" -eq 0 ] || exit 1
style="${style#lint: passed, }"
links="${links#links: passed, }"
shell="${shell#shell: passed, }"
echo "lint: passed, the style of ${style% files} Swift files, ${links% files} Markdown files and ${shell% files} shell scripts"
