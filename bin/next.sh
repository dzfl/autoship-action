#!/usr/bin/env bash
# autoship "start the next one". autoship works on one issue at a time per repository: while a pull request by autoship
# (branch starting with claude/, no hold label) is open, nothing new is started. When one finishes or stops, run this.
# It re-adds the go label to the oldest open issue that has the go label, has no hold label and has no open pull request yet.
# Re-adding the label starts the build job again. Run it with Claude's token: labels added with the workflow's own
# GITHUB_TOKEN do not start workflows.
#
# Usage: bin/next.sh <owner/name>
# Settings: AUTOSHIP_LABEL [claude], AUTOSHIP_HOLD_LABEL [needs-you]
set -euo pipefail
repo=${1:?usage: next.sh <owner/name>}
go=${AUTOSHIP_LABEL:-claude}
hold=${AUTOSHIP_HOLD_LABEL:-needs-you}

here=$(dirname "${BASH_SOURCE[0]}")
footer=$(cat "$here/issue-footer.jq")
. "$here/urlencode.sh"
encoded_go=$(urlencode "$go")
export AUTOSHIP_HOLD_LABEL=$hold # read by the jq filters below as env.AUTOSHIP_HOLD_LABEL

# Still working on a pull request? Then do not start another.
busy=$(gh api "repos/$repo/pulls?state=open&per_page=100" --jq '[.[] | select((.head.ref | startswith("claude/")) and ([.labels[].name] | index(env.AUTOSHIP_HOLD_LABEL) | not))] | length')
[ "$busy" -eq 0 ] || { echo "next: a pull request is still in progress"; exit 0; }

# Oldest issue that is not waiting on a pull request ("Closes #n" in an open autoship pull request)
prs=$(gh api "repos/$repo/pulls?state=open&per_page=100" --jq "$footer "'.[] | select(.head.ref | startswith("claude/")) | issue_footer')
candidates=$(gh api "repos/$repo/issues?state=open&labels=$encoded_go&sort=created&direction=asc&per_page=100" --jq '.[] | select(.pull_request | not) | select([.labels[].name] | index(env.AUTOSHIP_HOLD_LABEL) | not) | .number')
for n in $candidates; do
  grep -Fxq -- "$n" <<<"$prs" && continue
  gh api -X DELETE "repos/$repo/issues/$n/labels/$encoded_go" --silent
  gh api -X POST "repos/$repo/issues/$n/labels" -f "labels[]=$go" --silent
  echo "next: started #$n"; exit 0
done
echo "next: nothing to start"
