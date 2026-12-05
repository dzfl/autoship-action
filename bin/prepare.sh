#!/usr/bin/env bash
# Prepares one autoship job before Claude runs. Called by action.yml from the repository's working folder (rerun needs
# no checkout). Links this action at .autoship so Claude can run .autoship/bin/next.sh.
#
# Usage:
#   bin/prepare.sh build   <issue number>   build job (an issue got the go label)
#   bin/prepare.sh rerun   <branch>         rerun job (a review or test workflow failed on a branch); Claude never runs
#   bin/prepare.sh steward <branch>         steward job (a review or test workflow finished on a branch)
# Needs GH_TOKEN (the workflow's GITHUB_TOKEN) and GITHUB_REPOSITORY. EVENT_HEAD (rerun, steward) is the head SHA of the
# event that started the job; the gate waits when the pull request has moved on from it. EVENT_RUN (rerun) is the id of
# the workflow run whose end started the job. RUNNER_KIND (rerun) is where the job runs: github-hosted or self-hosted.
# Writes to $GITHUB_OUTPUT:
#   run=1         Claude should run (otherwise the job ends here)
#   prompt        the prompt for Claude
#   claude_args   the arguments for Claude Code (model and allowed tools)
#   pr, result, head   (rerun, steward) the pull request, the gate's line, the commit the gate checked
#   reran=true    (rerun) the failed jobs of the run EVENT_RUN were rerun; the steward job should not run for this event
# The rerun is the only step that needs actions: write, so it has a job of its own: Claude's environment gets the token of
# the job it runs in, and a job with Claude must not carry that permission.
#
# Settings (environment variables; defaults in brackets):
#   AUTOSHIP_MODEL         model for Claude [opus]
#   AUTOSHIP_LABEL         go label [claude]
#   AUTOSHIP_HOLD_LABEL    label that means "waiting for a person" [needs-you]
#   AUTOSHIP_NOTIFY        who to mention when autoship stops [the repository owner]
#   AUTOSHIP_RELATED_TOKEN read token used to clone the repositories listed in .github/related-repos into ~/repos/<name> [none]
#   plus the gate's settings (bin/gate.sh)
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd -P)
mode=${1:?usage: prepare.sh build|rerun|steward <issue number|branch>}
arg=${2:?usage: prepare.sh build|rerun|steward <issue number|branch>}
repo=${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}
out=${GITHUB_OUTPUT:-/dev/stdout}
model=${AUTOSHIP_MODEL:-opus}
label=${AUTOSHIP_LABEL:-claude}
hold=${AUTOSHIP_HOLD_LABEL:-needs-you}
notify=${AUTOSHIP_NOTIFY:-${repo%%/*}}

put() { # <key> <value> (value may span lines)
  local d="EOF_$RANDOM$RANDOM"
  printf '%s<<%s\n%s\n%s\n' "$1" "$d" "$2" "$d" >>"$out"
}

# Fill {{NAME}} placeholders in a prompt file
render() { # <file> NAME=value…
  local text
  text=$(<"$1"); shift
  local kv
  for kv in "$@"; do text=${text//"{{${kv%%=*}}}"/"${kv#*=}"}; done
  printf '%s' "$text"
}

# Commits by Claude, and files that must never be committed
setup_workspace() {
  git config --global user.name 'claude[bot]'
  git config --global user.email '209825114+claude[bot]@users.noreply.github.com'
  printf '%s\n' .autoship .autoship/ .autoship-body.md >>"$(git rev-parse --git-dir)/info/exclude"
  [ -e .autoship ] || ln -s "$here" .autoship
}

common_tools='Bash(gh pr view:*),Bash(gh pr diff:*),Bash(gh issue view:*),Bash(gh issue comment:*),Bash(gh issue edit:*),Bash(gh api:*),Bash(gh run list:*),Bash(gh run view:*),Bash(git add:*),Bash(git commit:*),Bash(git push:*),Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(bash .github/scripts/*),Bash(.github/scripts/*),Bash(bash .autoship/bin/next.sh:*),Edit,Write,Read,Glob,Grep'

build() {
  local issue=$1 busy dep
  busy=$(AUTOSHIP_HOLD_LABEL=$hold gh api "repos/$repo/pulls?state=open&per_page=100" --jq '[.[] | select((.head.ref | startswith("claude/")) and ([.labels[].name] | index(env.AUTOSHIP_HOLD_LABEL) | not))] | length')
  if [ "$busy" -gt 0 ]; then echo "A pull request is still in progress; bin/next.sh starts this issue later."; return 0; fi
  setup_workspace
  if [ -n "${AUTOSHIP_RELATED_TOKEN:-}" ] && [ -f .github/related-repos ]; then
    mkdir -p ~/repos
    for dep in $(grep -vE '^\s*(#|$)' .github/related-repos); do
      [ -d ~/repos/"${dep#*/}" ] && continue
      git clone -q --depth 1 "https://x-access-token:${AUTOSHIP_RELATED_TOKEN}@github.com/$dep.git" ~/repos/"${dep#*/}" || { echo "could not clone $dep"; continue; }
      git -C ~/repos/"${dep#*/}" remote set-url origin "https://github.com/$dep.git"
    done
  fi
  echo run=1 >>"$out"
  put prompt "$(render "$here/prompts/build.md" ISSUE="$issue" REPO="$repo" NOTIFY="$notify" LABEL="$label" HOLD_LABEL="$hold")"
  put claude_args "--model $model --allowedTools \"Bash(gh pr create:*),$common_tools\""
}

# Find the open pull request of <branch> and run the gate on it. Sets pr, head and line (the gate's line); pr is empty
# when there is no open pull request.
inspect() { # <branch>
  local snapshot rc=0 gate
  snapshot=$(gh api "repos/$repo/pulls?state=open&head=${repo%%/*}:$1" --jq '.[] | [.number, .head.sha] | @tsv')
  IFS=$'\t' read -r pr head <<<"$snapshot"
  [ -n "$pr" ] || { echo "No open pull request for $1 (already merged or closed)."; return 0; }
  [ -n "$head" ] || { echo "Missing head SHA for pull request $pr" >&2; return 1; }
  gate=$(bash "$here/bin/gate.sh" "$repo" "$pr" "$head" "${EVENT_HEAD:-}" 2>&1) || rc=$?
  echo "$gate"
  line=$(grep -E '^(ok|wait|refuse|error):' <<<"$gate" | tail -n1)
  [ -n "$line" ] || line="error: the gate printed no result (exit code $rc)"
  { echo "pr=$pr"; echo "head=$head"; } >>"$out"
  put result "$line"
}

# Rerun the failed jobs of the run that started this job (EVENT_RUN), once. Only that run is rerun: its end is known to
# start autoship again, while a run of a workflow that autoship.yml does not list would end without anyone looking.
# Succeeds only when that run has failed jobs, all on their first attempt, and the rerun started; otherwise the steward
# job goes on and Claude looks at the failure (a second failure, a failure in another run, a check that is not an Actions
# job, or no permission). A cancelled or timed out job is not rerun: a run cancelled by a newer one (cancel-in-progress)
# would cancel that newer run in turn.
rerun_once() {
  local jobs job info run attempt conclusion mine=""
  [ -n "${EVENT_RUN:-}" ] || return 1
  [ -f "$out" ] && jobs=$(sed -n 's/^failed_jobs=//p' "$out" | tail -n1) || jobs=""
  for job in $jobs; do
    info=$(gh api "repos/$repo/actions/jobs/$job" --jq '[.run_id, .run_attempt, .conclusion] | @tsv') || return 1
    IFS=$'\t' read -r run attempt conclusion <<<"$info"
    [ "$run" = "$EVENT_RUN" ] || continue
    [ "$attempt" = 1 ] && [ "$conclusion" = failure ] || return 1
    mine=1
  done
  [ -n "$mine" ] || return 1
  gh api -X POST "repos/$repo/actions/runs/$EVENT_RUN/rerun-failed-jobs" --silent || { echo "Could not rerun run $EVENT_RUN; the steward job goes on."; return 1; }
  echo "Reran the failed jobs of run $EVENT_RUN once; autoship starts again when they finish."
}

# This job's token has actions: write. A runner that keeps its files between jobs hands that token to whatever an earlier
# job left behind (for example a gh placed first on the PATH by a job that ran Claude), and nothing in this script can
# prevent that: the token reaches the runner before the script starts. So the job only warns. A self-hosted runner that
# is created fresh for each job is safe, but looks the same from here.
rerun() {
  local pr="" head="" line=""
  [ "${RUNNER_KIND:-}" != self-hosted ] || echo "::warning title=autoship rerun job on a self-hosted runner::This job has actions: write. If this runner keeps its files between jobs and also runs the jobs with Claude, something left behind by Claude can use that permission. Set runs-on of the rerun job to ubuntu-latest, or to a runner that shares nothing with the runner Claude uses (see \"Set up a repository\" in the README of autoship-action)."
  inspect "$1"
  [[ $line == "refuse: checks failed ("* ]] || { echo "Nothing to rerun."; return 0; }
  if rerun_once; then echo reran=true >>"$out"; fi
}

steward() {
  local pr="" head="" line=""
  inspect "$1"
  [ -n "$pr" ] || return 0
  [[ $line != wait:* ]] || { echo "Waiting; this job starts again when the next review or test finishes."; return 0; }
  setup_workspace
  echo run=1 >>"$out"
  put prompt "$(render "$here/prompts/steward.md" PR="$pr" REPO="$repo" RESULT="$line" HEAD="$head" NOTIFY="$notify" LABEL="$label" HOLD_LABEL="$hold" REVIEW_BOT="${AUTOSHIP_REVIEW_BOT:-claude[bot]}")"
  put claude_args "--model $model --allowedTools \"Bash(gh pr merge:*),Bash(gh pr edit:*),Bash(gh pr comment:*),$common_tools\""
}

case $mode in
  build) build "$arg" ;;
  rerun) rerun "$arg" ;;
  steward) steward "$arg" ;;
  *) echo "usage: prepare.sh build|rerun|steward <issue number|branch>" >&2; exit 64 ;;
esac
