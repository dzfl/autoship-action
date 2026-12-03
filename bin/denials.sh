#!/usr/bin/env bash
# Prints the tool calls Claude was not allowed to make (tool name and the start of the command or path).
# The action hides Claude's full output by default; this shows only what was refused, as a hint for widening the
# allowed tools in bin/prepare.sh. Usage: bin/denials.sh [<execution file>] (default: $RUNNER_TEMP/claude-execution-output.json)
f=${1:-${RUNNER_TEMP:-/tmp}/claude-execution-output.json}
[ -s "$f" ] || exit 0
jq -r '[.[] | select(.type == "result") | .permission_denials // [] | .[] | "\(.tool_name) \(.tool_input.command // .tool_input.file_path // "" | tostring | .[0:150])"] | unique | .[]' "$f" | sed 's/^/denied: /' || true
