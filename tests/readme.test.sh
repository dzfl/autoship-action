#!/usr/bin/env bash
# bash tests/readme.test.sh — checks that README.md and its translation README.ja.md have the same shape:
# the same number of headings, and the same entries in the first column of the Settings and Files tables.
# A change to one of them belongs in the same pull request as the matching change to the other.
set -u
cd "$(dirname "$0")/.." || exit 1
fail=0
same() { # <name> <command that prints the part to compare, given a file>
  if [ "$($2 README.md)" = "$($2 README.ja.md)" ]; then echo "ok   $1"
  else echo "FAIL $1 (change README.md and README.ja.md together)"; diff <($2 README.md) <($2 README.ja.md); fail=1; fi
}
headings() { grep -c '^##* ' "$1"; }
entries() { grep -oE '^\| `[^|]*` \|' "$1"; }
same "README.ja.md has as many headings as README.md" headings
same "README.ja.md lists the same inputs and files as README.md" entries
exit $fail
