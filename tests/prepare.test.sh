#!/usr/bin/env bash
# bash tests/prepare.test.sh — checks bin/prepare.sh: waits while another pull request is in progress, and fills in the prompt.
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
prepare=$here/../bin/prepare.sh
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"; printf '#!/bin/sh\nexec python3 "%s/fake-gh.py" "$@"\n' "$here" >"$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
PATH="$tmp/bin:$PATH"
export GITHUB_REPOSITORY=o/app HOME=$tmp/home; mkdir -p "$HOME"
unset AUTOSHIP_NOTIFY AUTOSHIP_LABEL AUTOSHIP_HOLD_LABEL AUTOSHIP_MODEL AUTOSHIP_RELATED_TOKEN
fail=0
R=repos__o__app
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

setup() { # <name>
  export FAKE_GH=$tmp/$1; rm -rf "$FAKE_GH"; mkdir -p "$FAKE_GH"
  export GITHUB_OUTPUT=$FAKE_GH/out; : >"$GITHUB_OUTPUT"
  w=$FAKE_GH/work; mkdir -p "$w"; git -C "$w" init -q; cd "$w"
}

setup idle; echo '[]' >"$FAKE_GH/${R}__pulls@state=open.json"
bash "$prepare" build 5 >/dev/null
ok "build: runs when no pull request is in progress" 'grep -q "^run=1$" "$GITHUB_OUTPUT"'
ok "build: the prompt names the issue and mentions the owner" 'grep -q "Finish issue #5 in o/app" "$GITHUB_OUTPUT" && grep -q "@o\"" "$GITHUB_OUTPUT"'
ok "build: no placeholder is left" '! grep -q "{{" "$GITHUB_OUTPUT"'
ok "build: uses opus by default" 'grep -q -- "--model opus" "$GITHUB_OUTPUT"'
ok "build: the body file and .autoship/ are kept out of commits" 'grep -qx ".autoship-body.md" .git/info/exclude && grep -qx ".autoship" .git/info/exclude && [ -L .autoship ]'

setup busy; echo '[{"head":{"ref":"claude/issue-3"},"labels":[]}]' >"$FAKE_GH/${R}__pulls@state=open.json"
bash "$prepare" build 5 >/dev/null
ok "build: waits while another pull request is in progress" '! grep -q "^run=1$" "$GITHUB_OUTPUT"'

setup held; echo '[{"head":{"ref":"claude/issue-3"},"labels":[{"name":"needs-you"}]}]' >"$FAKE_GH/${R}__pulls@state=open.json"
bash "$prepare" build 5 >/dev/null
ok "build: a pull request waiting for a person does not block" 'grep -q "^run=1$" "$GITHUB_OUTPUT"'

setup gone; echo '[]' >"$FAKE_GH/${R}__pulls@state=open&head=o:x.json"
bash "$prepare" steward x >/dev/null
ok "steward: does nothing when the pull request is gone" '! grep -q "^run=1$" "$GITHUB_OUTPUT"'
exit $fail
