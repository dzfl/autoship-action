#!/usr/bin/env bash
# autoship gate: decides whether a pull request may be merged, using only conditions a machine can check.
# Anything that needs judgement is handed to a person instead.
#
# Usage: bin/gate.sh <owner/name> <PR number> [expected head SHA] [head SHA of the event that started the job]
# Prints one line: "ok: …", "wait: …" or "refuse: …".
# Exit codes: 0 = ok, 1 = refuse (hand over to a person), 2 = wait (review or checks still running), 3 = GitHub could not be reached.
#
# Settings (environment variables; defaults in brackets):
#   AUTOSHIP_MERGE_MARKER  regex for the line in AGENTS.md (default branch) that allows merging ['^(- )?autoship-merge: allow[[:space:]]*$']
#   AUTOSHIP_REVIEW_CHECK  name of the review job (the check run that runs /code-review) [claude-review]
#   AUTOSHIP_REVIEW_BOT    login that posts review findings [claude[bot]]
#   AUTOSHIP_HOLD_LABEL    label that means "waiting for a person" [needs-you]
set -euo pipefail

merge_marker=${AUTOSHIP_MERGE_MARKER:-'^(- )?autoship-merge: allow[[:space:]]*$'}
review_check=${AUTOSHIP_REVIEW_CHECK:-claude-review}
review_bot=${AUTOSHIP_REVIEW_BOT:-'claude[bot]'}
hold_label=${AUTOSHIP_HOLD_LABEL:-needs-you}
# Comments by autoship itself (progress comments and [Coder]/[Steward] notes). They are posted under the same bot
# login as the review, so they are told apart by how they start, and never counted as review findings.
own_re='^[*_[:space:]]*(Claude (finished|Code is working|is working)|\\[(Coder|Steward)\\])'
important_re='^[*_[:space:]]*Important\b' # /code-review rates findings Important, Pre-existing or Nit; only Important blocks
skip_re='\[(skip ci|ci skip|no ci|skip actions|actions skip)\]' # GitHub skips all workflows (including the review) for these

# Files that change the rules and permissions of the repository. A pull request touching them is never merged automatically.
protected() { # <path>
  local base=${1##*/}
  case $base in AGENTS.md | CLAUDE.md | REVIEW.md) return 0 ;; esac
  case /$1 in */.claude/* | /.github/workflows/*) return 0 ;; esac
  return 1
}

api() { gh api "$@" || { echo "error: could not reach GitHub ($*)" >&2; return 3; }; }

# Print every page (100 items per page). <jq> applies to one page; <count> is a jq expression giving the page size.
pages() { # <path (may contain ?)> <jq> [<count>]
  local p=1 sep='?' out n
  [[ $1 == *\?* ]] && sep='&'
  while :; do
    out=$(api "$1${sep}per_page=100&page=$p" --jq "(${3:-length}), ($2)") || return 3
    n=${out%%$'\n'*}
    [ "$out" = "$n" ] || printf '%s\n' "${out#*$'\n'}"
    [ "$n" -lt 100 ] && return 0
    p=$((p + 1))
  done
}

check() { # <repo> <PR> [expected head SHA] [head SHA of the event]
  local repo=$1 pr=$2 info state draft head base labels agents files f msg bad="" runs job failed_jobs="" pending="" failed="" review="" skipped="" found started st c n lines

  info=$(api "repos/$repo/pulls/$pr" --jq '.state, .draft, .head.sha, .base.ref, ([.labels[].name] | join(","))') || return 3
  { read -r state; read -r draft; read -r head; read -r base; read -r labels; } <<<"$info"
  [ "$state" = open ] || { echo "refuse: the pull request is not open ($state)"; return 1; }
  if [ -n "${3:-}" ] && [ "$head" != "$3" ]; then
    echo "wait: the pull request head changed; waiting for checks on the new commit"; return 2
  fi
  [ "$draft" = false ] || { echo "refuse: the pull request is a draft"; return 1; }
  [[ ,$labels, != *,$hold_label,* ]] || { echo "refuse: the pull request has the $hold_label label"; return 1; }

  agents=$(gh api -H 'Accept: application/vnd.github.raw' "repos/$repo/contents/AGENTS.md" 2>/dev/null) || agents=""
  grep -Eq "$merge_marker" <<<"$agents" || { echo "refuse: AGENTS.md on the default branch does not allow automatic merging"; return 1; }

  files=$(pages "repos/$repo/pulls/$pr/files" '.[] | .filename, (.previous_filename // empty)') || return 3
  while IFS= read -r f; do
    [ -n "$f" ] && protected "$f" && bad+="${bad:+, }$f"
  done <<<"$files"
  [ -z "$bad" ] || { echo "refuse: it changes files that set the rules and permissions ($bad)"; return 1; }

  # A skip marker stops every workflow, so the review would never run. Hand over instead of waiting.
  msg=$(api "repos/$repo/commits/$head" --jq .commit.message) || return 3
  ! grep -Eiq "$skip_re" <<<"$msg" || { echo "refuse: the latest commit ${head:0:7} has a [skip ci] style marker, so the review does not run"; return 1; }
  # An event for an older commit: the checks on the latest commit start the steward again, so leave it to them.
  if [ -n "${4:-}" ] && [ "$head" != "$4" ]; then
    echo "wait: this event is for an older commit; the checks on ${head:0:7} start the steward again"; return 2
  fi

  # Is there a review workflow on the default branch? Without one the review never runs.
  found=""
  for f in $(gh api "repos/$repo/contents/.github/workflows?ref=$base" --jq '.[] | select(.type == "file") | .path' 2>/dev/null); do
    [[ $(gh api -H 'Accept: application/vnd.github.raw' "repos/$repo/contents/$f?ref=$base" 2>/dev/null) == */code-review* ]] && { found=1; break; }
  done
  [ -n "$found" ] || { echo "refuse: there is no review workflow (one that runs /code-review)"; return 1; }

  # Checks on the latest commit. The review is one of them.
  runs=$(pages "repos/$repo/commits/$head/check-runs" '
    .check_runs[] |
    (if .app.slug == "github-actions" then (.details_url // "" | split("/job/")[1]) else null end) as $job |
    [($job // "-"), .name, .status, (.conclusion // ""), (.started_at // "")] | @tsv' '.check_runs | length') || return 3
  while IFS=$'\t' read -r job n st c started; do
    [ -n "$n" ] || continue
    if [ "$st" != completed ]; then pending+="${pending:+, }$n"
    elif [[ ! $c =~ ^(success|neutral|skipped)$ ]]; then
      if [[ $job =~ ^[0-9]+$ ]]; then failed_jobs+="${failed_jobs:+ }$job"; fi
      failed+="${failed:+, }$n ($c)"
    elif [ "$n" = "$review_check" ] && [ "$c" = success ]; then [[ $started < "$review" ]] || review=$started
    elif [ "$n" = "$review_check" ]; then skipped=1
    fi
  done <<<"$runs"
  st=$(api "repos/$repo/commits/$head/status" --jq '.state + " " + (.total_count | tostring)') || return 3
  if [ -n "$failed" ]; then
    if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "failed_jobs=$failed_jobs" >>"$GITHUB_OUTPUT"; fi
    echo "refuse: checks failed ($failed)"; return 1
  fi
  case $st in failure* | error*) echo "refuse: the commit status is ${st% *}"; return 1 ;; esac
  [ -z "$pending" ] || { echo "wait: checks are still running ($pending)"; return 2; }
  case $st in "pending 0") ;; pending*) echo "wait: the commit status is pending"; return 2 ;; esac
  if [ -z "$review" ]; then
    [ -z "$skipped" ] || { echo "refuse: the review ($review_check) of the latest commit ${head:0:7} was skipped"; return 1; }
    echo "wait: the review ($review_check) of the latest commit ${head:0:7} has not run yet"; return 2
  fi

  # Important findings on the latest commit (line comments, and pull request comments posted after the review started)
  lines=$(pages "repos/$repo/pulls/$pr/comments" ".[] | select(.user.login == \"$review_bot\" and .in_reply_to_id == null and .original_commit_id == \"$head\") | .body | split(\"\\n\")[0]") || return 3
  lines+=$'\n'$(pages "repos/$repo/issues/$pr/comments" ".[] | select(.user.login == \"$review_bot\" and .created_at >= \"$review\" and ((.body | test(\"$own_re\")) | not)) | .body | split(\"\\n\")[]") || return 3
  n=$(grep -Ec "$important_re" <<<"$lines" || true)
  [ "$n" -eq 0 ] || { echo "refuse: the review of the latest commit ${head:0:7} has $n Important finding(s)"; return 1; }

  echo "ok: ${head:0:7} has no Important findings, reported checks have no failures, and AGENTS.md allows merging"
}

main() {
  local repo=${1:-} pr=${2:-} rc=0
  [ -n "$repo" ] && [ -n "$pr" ] || { sed -n '5,6p' "$0" >&2; exit 64; }
  check "$repo" "$pr" "${3:-}" "${4:-}" || rc=$?
  exit "$rc"
}

[ "${BASH_SOURCE[0]}" != "$0" ] || main "$@"
