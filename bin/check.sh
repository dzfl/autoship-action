#!/usr/bin/env bash
# autoship check: keeps an issue from stopping silently. Runs outside Claude.
#
# Usage:
#   bin/check.sh verify build   <issue number>
#   bin/check.sh verify steward <PR number> <head SHA the gate checked> <the gate's line>
#       Last step of a build or steward job, after Claude finished without an error (action.yml). Only reads.
#       Fails when nothing moved: no pull request and no question (build); not merged, no fix pushed, no check started
#       again and nobody asked (steward). A silent stop becomes a failed job.
#   bin/check.sh report build   <issue number> <result of the build job>
#   bin/check.sh report steward <branch>       <result of the steward job>
#       A separate job that runs after build and steward (examples/autoship.yml). <result> is needs.<job>.result.
#       For failure and cancelled (a timeout is one of them): comments on the issue (mentioning AUTOSHIP_NOTIFY), adds the
#       hold label and removes the go label. Nothing happens when the issue or pull request is already waiting for a
#       person, when build left a pull request, when the pull request has moved to a newer commit, or when the job was
#       cancelled before it started. When steward stopped after the pull request was merged
#       or closed, it only comments. Its token needs issues: write, pull-requests: write and actions: read.
# Exit codes: 0 = fine or reported, 1 = verify found that nothing moved, 3 = GitHub could not be reached.
#
# Needs GH_TOKEN and GITHUB_REPOSITORY. report also needs GITHUB_RUN_ID and, for steward, EVENT_HEAD (the head SHA of
# the event that started the job). Settings (environment variables; defaults in brackets):
#   AUTOSHIP_LABEL        go label [claude]
#   AUTOSHIP_HOLD_LABEL   label that means "waiting for a person" [needs-you]
#   AUTOSHIP_NOTIFY       who to mention [the repository owner]
#   AUTOSHIP_VERIFY_WAIT  seconds between the 3 looks of verify, to let GitHub catch up [10]
set -euo pipefail
usage='usage: check.sh verify build <issue> | verify steward <PR> <head> <line> | report build <issue> <result> | report steward <branch> <result>'
action=${1:?$usage}
mode=${2:?$usage}
arg=${3:?$usage}
repo=${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}
here=$(dirname "${BASH_SOURCE[0]}")
footer=$(cat "$here/issue-footer.jq")
. "$here/urlencode.sh"
go=${AUTOSHIP_LABEL:-claude}
hold=${AUTOSHIP_HOLD_LABEL:-needs-you}
notify=${AUTOSHIP_NOTIFY:-${repo%%/*}}
wait=${AUTOSHIP_VERIFY_WAIT:-10}

api() { gh api "$@" || { echo "error: could not reach GitHub ($*)" >&2; return 3; }; }
has() { [[ ,$1, == *,$2,* ]]; } # <comma-separated labels> <label>

# Did the build job leave the issue in a state from which autoship goes on, or in a person's hands?
build_moved() { # <issue>
  local info state labels prs
  info=$(api "repos/$repo/issues/$1" --jq '.state, ([.labels[].name] | join(","))') || return 3
  { read -r state; read -r labels; } <<<"$info"
  [ "$state" = open ] || return 0
  # Claude asked a question (hold label on, go label off). A hold label left from an earlier question does not count.
  if has "$labels" "$hold" && ! has "$labels" "$go"; then return 0; fi
  prs=$(api "repos/$repo/pulls?state=open&per_page=100" --jq "$footer "'.[] | select(.head.ref | startswith("claude/")) | issue_footer') || return 3
  grep -Fxq -- "$1" <<<"$prs"
}

# Did the steward job leave the pull request merged, changed, being checked again, or in a person's hands?
steward_moved() { # <PR> <head the gate checked> <the gate's line>
  local info state now labels job run attempt name current jobs
  info=$(api "repos/$repo/pulls/$1" --jq '.state, .head.sha, ([.labels[].name] | join(","))') || return 3
  { read -r state; read -r now; read -r labels; } <<<"$info"
  [ "$state" = open ] || return 0  # merged or closed
  ! has "$labels" "$hold" || return 0 # stopped and handed to a person
  [ "$now" = "$2" ] || return 0     # a fix was pushed; the review runs again
  [[ $3 == "refuse: checks failed ("* ]] || return 1
  # Each failed job identifies its original workflow attempt even after a fast rerun completes.
  for job in ${FAILED_JOBS:-}; do
    info=$(api "repos/$repo/actions/jobs/$job" --jq '[.run_id, .run_attempt, .name] | @tsv') || return 3
    IFS=$'\t' read -r run attempt name <<<"$info"
    current=$(api "repos/$repo/actions/runs/$run" --jq '.run_attempt') || return 3
    if [ "$current" -gt "$attempt" ]; then
      jobs=$(api --paginate "repos/$repo/actions/runs/$run/attempts/$current/jobs?per_page=100" --jq '.jobs[].name') || return 3
      if grep -Fxq -- "$name" <<<"$jobs"; then return 0; fi
    fi
  done
  return 1
}

verify() {
  local rc try
  for try in 1 2 3; do
    rc=0
    case $mode in
      build) build_moved "$arg" || rc=$? ;;
      steward) steward_moved "$arg" "${1:?$usage}" "${2:?$usage}" || rc=$? ;;
      *) echo "$usage" >&2; exit 64 ;;
    esac
    [ "$rc" -ne 0 ] && [ "$try" -lt 3 ] || break # look again: GitHub may lag, or be out of reach for a moment
    sleep "$wait"
  done
  [ "$rc" -ne 0 ] || return 0
  [ "$rc" -eq 1 ] || return "$rc"
  case $mode in
    build) echo "error: Claude finished, but issue #$arg has no autoship pull request and no question for a person" ;;
    steward) echo "error: Claude finished, but pull request #$arg was left as it was (${1:0:7}; not merged, no fix pushed, no check started again, nobody asked). The gate had said: $2" ;;
  esac
  return 1
}

# Tell a person on <issue or pull request to comment on>, put <issue or pull request to hold> on hold, take <issue> out of the queue
tell() { # <number to comment on> <number to hold or ""> <issue or ""> <text>
  api -X POST "repos/$repo/issues/$1/comments" -f "body=**[autoship]** @$notify $4" --silent || return 3
  [ -n "$2" ] || { echo "check: told @$notify on #$1"; return 0; }
  if [ -n "$3" ]; then
    local encoded labels
    encoded=$(urlencode "$go")
    if ! gh api -X DELETE "repos/$repo/issues/$3/labels/$encoded" --silent; then
      labels=$(api "repos/$repo/issues/$3" --jq '[.labels[].name] | join(",")') || return 3
      if has "$labels" "$go"; then echo "error: issue #$3 still has the $go label" >&2; return 3; fi
    fi
  fi
  api -X POST "repos/$repo/issues/$2/labels" -f "labels[]=$hold" --silent || return 3
  echo "check: told @$notify on #$1 and added the $hold label to #$2"
}

report() {
  local result=${1:?$usage} how rc=0 started info pr head labels issue
  local fields="$footer "'.[0] // empty | .number, .head.sha, ([.labels[].name] | join(",")), issue_footer'
  local url="${GITHUB_SERVER_URL:-https://github.com}/$repo/actions/runs/${GITHUB_RUN_ID:-}"
  case $result in
    failure) how="failed" ;;
    cancelled) how="was cancelled or timed out" ;; # a job that runs out of time ends as cancelled
    *) echo "check: the $mode job ended with $result; nothing to do"; return 0 ;;
  esac
  # The reporter only handles cancellations after job steps started.
  if [ "$result" = cancelled ]; then
    started=$(api "repos/$repo/actions/runs/$GITHUB_RUN_ID/jobs?per_page=100" --jq '[.jobs[] | select(.conclusion == "cancelled" and (.steps | length) > 0)] | length') || return 3
    [ "$started" -gt 0 ] || { echo "check: the $mode job was cancelled before it started; nothing to do"; return 0; }
  fi
  case $mode in
    build)
      build_moved "$arg" || rc=$?
      [ "$rc" -ne 3 ] || return 3
      [ "$rc" -ne 0 ] || { echo "check: issue #$arg is closed, waiting for a person, or has a pull request; nothing to do"; return 0; }
      tell "$arg" "$arg" "$arg" "The build job for this issue $how before opening a pull request: $url

To try again, add the \`$go\` label to this issue again."
      ;;
    steward)
      info=$(api "repos/$repo/pulls?state=open&head=${repo%%/*}:$arg" --jq "$fields") || return 3
      if [ -z "$info" ]; then
        # The job stopped after the pull request was merged or closed: what comes after (the report, the next issue) may be missing
        info=$(api "repos/$repo/pulls?state=closed&head=${repo%%/*}:$arg&sort=updated&direction=desc" --jq "$fields") || return 3
        [ -n "$info" ] || { echo "check: no pull request for $arg; nothing to do"; return 0; }
        { read -r pr; read -r head; read -r labels || true; read -r issue || true; } <<<"$info" # the last lines are missing when empty
        tell "${issue:-$pr}" "" "" "The steward job for pull request #$pr $how after the pull request was merged or closed: $url

The report on the issue and the start of the next labelled issue may be missing. To start a waiting issue, add the \`$go\` label to it again."
        return 0
      fi
      { read -r pr; read -r head; read -r labels || true; read -r issue || true; } <<<"$info" # the last lines are missing when empty
      # A stale workflow event can still hand off the latest commit. Prefer the SHA Prepare actually used.
      # If the runner lost its outputs, notify without changing labels on an unidentified commit.
      if [ -z "${CHECKED_HEAD:-}" ] && [ "$head" != "${EVENT_HEAD:-}" ]; then
        tell "${issue:-$pr}" "" "" "The steward job for pull request #$pr $how: $url. The checked commit is unavailable; please check the current run."
        return $?
      fi
      if [ "$head" != "${CHECKED_HEAD:-${EVENT_HEAD:-}}" ]; then
        echo "check: pull request #$pr has moved to a different commit"; return 0
      fi
      ! has "$labels" "$hold" || { echo "check: pull request #$pr is already waiting for a person; nothing to do"; return 0; }
      tell "${issue:-$pr}" "$pr" "$issue" "The steward job for pull request #$pr $how: $url

Nothing more happens to the pull request on its own, so it now has the \`$hold\` label. If it looks fine, merge it on GitHub. To let autoship try again, remove the \`$hold\` label and re-run the failed job. Otherwise close it, write what to change on the issue, and add the \`$go\` label to the issue again."
      ;;
    *) echo "$usage" >&2; exit 64 ;;
  esac
}

case $action in
  verify) verify "${@:4}" ;;
  report) report "${@:4}" ;;
  *) echo "$usage" >&2; exit 64 ;;
esac
