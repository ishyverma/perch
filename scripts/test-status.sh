#!/bin/bash
# Tests perch-status, the helper Claude Code runs as its status line.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cc -Wall -Wextra -Werror -o "$work/perch-status" Sources/PerchStatus/main.c
fail() { echo "perch-status: $1" >&2; exit 1; }
folder="$work/it's here"; mkdir "$folder"
input='{"model":"m","text":"two words"}'

[[ -z "$(printf %s "$input" | "$work/perch-status" "$folder")" ]] || fail "printed something with no command saved"
[[ "$(cat "$folder/status.json")" == "$input" ]] || fail "did not save the status"

printf %s 'printf "mine: "; cat' > "$folder/command"
[[ "$(printf %s "$input" | "$work/perch-status" "$folder")" == "mine: $input" ]] || fail "did not run the user's command with the same input"

# More than one read, and more than the first buffer holds.
head -c 300000 /dev/zero | tr '\0' x > "$work/long"
"$work/perch-status" "$folder" < "$work/long" | tail -c +7 | cmp -s - "$work/long" || fail "lost part of a long input"
cmp -s "$folder/status.json" "$work/long" || fail "saved only part of a long input"

# The user's status line matters more than ours.
chmod 500 "$folder"
[[ "$(printf %s "$input" | "$work/perch-status" "$folder")" == "mine: $input" ]] || fail "a folder it cannot write to broke the user's command"
chmod 700 "$folder"
[[ -z "$(find "$folder" -name '*.tmp')" ]] || fail "left a temporary file behind"
echo "perch-status passed"
