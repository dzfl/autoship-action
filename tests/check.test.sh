#!/usr/bin/env bash
# bash tests/check.test.sh — checks bin/check.sh: verify fails when a job left nothing behind, and report tells a person
# when a job did not finish. GitHub is replaced by a fake gh (tests/fake-gh.py); writes are read from its log.
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
check=$here/../bin/check.sh
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"; printf '#!/bin/sh\nexec python3 "%s/fake-gh.py" "$@"\n' "$here" >"$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
PATH="$tmp/bin:$PATH"
unset AUTOSHIP_NOTIFY AUTOSHIP_LABEL AUTOSHIP_HOLD_LABEL
export GITHUB_REPOSITORY=o/app GITHUB_RUN_ID=100 GITHUB_EVENT_NAME=workflow_run GITHUB_WORKFLOW=autoship AUTOSHIP_VERIFY_WAIT=0
fail=0
R=repos__o__app
H=abc1234567

# Issue 5 has the go label and no pull request; pull request 7 (branch x) is open on the commit the gate checked
base() {
  export FAKE_GH=$tmp/$1; rm -rf "$FAKE_GH"; mkdir -p "$FAKE_GH"; cd "$FAKE_GH"
  echo '{"state":"open","labels":[{"name":"claude"}]}' >${R}__issues__5.json
  echo '[]' >${R}__pulls@state=open.json
  echo '{"state":"open","head":{"sha":"'$H'"},"labels":[]}' >${R}__pulls__7.json
  echo '{"total_count":1,"check_runs":[{"name":"test","status":"completed","conclusion":"failure"}]}' >${R}__commits__${H}__check-runs.json
  echo '[{"number":7,"labels":[],"body":"Summary\r\n\r\nCloses #5"}]' >"${R}__pulls@state=open&head=o:x.json"
  echo '[]' >"${R}__pulls@state=closed&head=o:x&sort=updated&direction=desc.json"
  echo '{"workflow_runs":[{"id":100,"event":"workflow_run","name":"autoship","status":"in_progress"},{"id":90,"event":"workflow_run","name":"autoship","status":"completed"}]}' >${R}__actions__runs.json
}
json() { python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); exec(sys.argv[2]); json.dump(d,open(p,"w"))' "$@"; }
open_pr='[{"head":{"ref":"claude/issue-5"},"body":"Closes #5"}]'

is() { # <name> <expected exit code> <expected start of output> <arguments of check.sh…>
  local name=$1 want=$2 start=$3 out rc=0
  shift 3
  out=$(bash "$check" "$@" 2>/dev/null) || rc=$?
  if [ "$rc" = "$want" ] && [[ $out == "$start"* ]]; then echo "ok   $name"
  else echo "FAIL $name -> exit $rc, output: $out"; fail=1; fi
}
wrote() { # <name> <pattern that must be in the log, or "" for no write at all>
  if [ -z "$2" ]; then [ ! -e log ]; else grep -Eq -- "$2" log 2>/dev/null; fi && echo "ok   $1" || { echo "FAIL $1 -> log: $(cat log 2>/dev/null)"; fail=1; }
}

# verify build: after Claude finished, the issue must have a pull request or a question
base vb-none;   is "verify build: fails when there is no pull request and no question" 1 "error: Claude finished, but issue #5" verify build 5
base vb-pr;     echo "$open_pr" >${R}__pulls@state=open.json; is "verify build: fine with an autoship pull request" 0 "" verify build 5
base vb-other;  echo '[{"head":{"ref":"claude/issue-6"},"body":"Closes #51"}]' >${R}__pulls@state=open.json; is "verify build: a pull request for another issue does not count" 1 "error:" verify build 5
base vb-asked;  json ${R}__issues__5.json 'd["labels"]=[{"name":"needs-you"}]'; is "verify build: fine when Claude asked a question" 0 "" verify build 5
base vb-stale;  json ${R}__issues__5.json 'd["labels"].append({"name":"needs-you"})'; is "verify build: a hold label left from an earlier question does not count" 1 "error:" verify build 5
base vb-closed; json ${R}__issues__5.json 'd["state"]="closed"'; is "verify build: fine when the issue is closed" 0 "" verify build 5
base vb-api;    rm ${R}__issues__5.json; is "verify build: exit 3 when GitHub cannot be reached" 3 "" verify build 5

# verify steward: after Claude finished, the pull request must be merged, changed, being checked again or on hold
base vs-ok;     is "verify steward: fails when the gate said ok and the pull request is still open" 1 "error: Claude finished, but pull request #7" verify steward 7 $H "ok: fine"
base vs-merged; json ${R}__pulls__7.json 'd["state"]="closed"'; is "verify steward: fine when merged or closed" 0 "" verify steward 7 $H "ok: fine"
base vs-hold;   json ${R}__pulls__7.json 'd["labels"]=[{"name":"needs-you"}]'; is "verify steward: fine when handed to a person" 0 "" verify steward 7 $H "refuse: x"
base vs-pushed; json ${R}__pulls__7.json 'd["head"]["sha"]="feedface00"'; is "verify steward: fine when a fix was pushed" 0 "" verify steward 7 $H "refuse: x"
base vs-rerun;  json ${R}__commits__${H}__check-runs.json 'd["check_runs"][0].update(status="queued",conclusion=None)'; is "verify steward: fine when a check was started again" 0 "" verify steward 7 $H "refuse: checks failed"
base vs-okrun;  json ${R}__commits__${H}__check-runs.json 'd["check_runs"][0].update(status="queued",conclusion=None)'; is "verify steward: a running check does not excuse a merge that did not happen" 1 "error:" verify steward 7 $H "ok: fine"
base vs-none;   is "verify steward: fails when the gate refused and nothing changed" 1 "error:" verify steward 7 $H "refuse: checks failed (test (failure))"

# report: nothing for jobs that finished or were skipped
base r-success; is "report: nothing for success" 0 "check: the steward job ended with success" report steward x success; wrote "report: success writes nothing" ""
base r-skipped; is "report: nothing for skipped" 0 "check: the build job ended with skipped" report build 5 skipped; wrote "report: skipped writes nothing" ""

# report steward: comment on the issue, hold the pull request, take the issue out of the queue
base rs-fail;   is "report steward: tells a person when the job failed" 0 "check: told @o on #5 and added the needs-you label to #7" report steward x failure
wrote "report steward: comments on the issue, mentioning the owner" '^POST repos/o/app/issues/5/comments body=\*\*\[autoship\]\*\* @o The steward job for pull request #7 failed: https://github.com/o/app/actions/runs/100$'
wrote "report steward: adds the hold label to the pull request" '^POST repos/o/app/issues/7/labels labels\[\]=needs-you$'
wrote "report steward: removes the go label from the issue" '^DELETE repos/o/app/issues/5/labels/claude$'
base rs-nolink; json "${R}__pulls@state=open&head=o:x.json" 'd[0]["body"]=None'; is "report steward: comments on the pull request when it names no issue" 0 "check: told @o on #7" report steward x failure
wrote "report steward: no issue, so no go label is removed" '^POST repos/o/app/issues/7/comments'; ! grep -q '^DELETE' log || { echo "FAIL report steward: removed a label without an issue"; fail=1; }
base rs-hold;   json "${R}__pulls@state=open&head=o:x.json" 'd[0]["labels"]=[{"name":"needs-you"}]'; is "report steward: nothing when already waiting for a person" 0 "check: pull request #7 is already waiting" report steward x failure; wrote "report steward: on hold writes nothing" ""
base rs-gone;   echo '[]' >"${R}__pulls@state=open&head=o:x.json"; is "report steward: nothing when the branch has no pull request" 0 "check: no pull request for x" report steward x failure; wrote "report steward: no pull request writes nothing" ""
base rs-merged; mv "${R}__pulls@state=open&head=o:x.json" "${R}__pulls@state=closed&head=o:x&sort=updated&direction=desc.json"; echo '[]' >"${R}__pulls@state=open&head=o:x.json"
is "report steward: tells a person when the job stopped after the merge" 0 "check: told @o on #5" report steward x failure
wrote "report steward: after the merge, says what may be missing" '^POST repos/o/app/issues/5/comments body=\*\*\[autoship\]\*\* @o The steward job for pull request #7 failed after the pull request was merged or closed: '
[ "$(wc -l <log)" -eq 3 ] && ! grep -Eq '^(DELETE|POST repos/o/app/issues/[0-9]+/labels)' log && echo "ok   report steward: after the merge, no label is changed" || { echo "FAIL report steward: after the merge changed labels -> $(cat log)"; fail=1; }
base rs-notify; out=$(AUTOSHIP_NOTIFY=someone AUTOSHIP_HOLD_LABEL=blocked AUTOSHIP_LABEL=go bash "$check" report steward x failure 2>/dev/null)
wrote "report: AUTOSHIP_NOTIFY is mentioned" '^POST repos/o/app/issues/5/comments body=\*\*\[autoship\]\*\* @someone '
wrote "report: AUTOSHIP_HOLD_LABEL is added" '^POST repos/o/app/issues/7/labels labels\[\]=blocked$'
wrote "report: AUTOSHIP_LABEL is removed" '^DELETE repos/o/app/issues/5/labels/go$'

# report: a cancelled job that a newer run replaced is left to that run
base rc-alone;  is "report: tells a person when a job was cancelled and no other run is going" 0 "check: told @o" report steward x cancelled
wrote "report: a cancelled job is described as cancelled or timed out" '@o The steward job for pull request #7 was cancelled or timed out: '
base rc-newer;  json ${R}__actions__runs.json 'd["workflow_runs"].append({"id":101,"event":"workflow_run","name":"autoship","status":"queued"})'; is "report: leaves a cancelled job to a newer run of this workflow" 0 "check: the steward job was cancelled and run 101" report steward x cancelled; wrote "report: cancelled with a newer run writes nothing" ""
base rc-other;  json ${R}__actions__runs.json 'd["workflow_runs"].append({"id":101,"event":"pull_request","name":"Review","status":"in_progress"})'; is "report: runs of other workflows do not count" 0 "check: told @o" report steward x cancelled
base rf-newer;  json ${R}__actions__runs.json 'd["workflow_runs"].append({"id":101,"event":"workflow_run","name":"autoship","status":"queued"})'; is "report: a failed job is told even when a newer run is going" 0 "check: told @o" report steward x failure

# report build: comment on the issue, hold it, take it out of the queue
base rb-fail;   GITHUB_EVENT_NAME=issues is "report build: tells a person when the job failed" 0 "check: told @o on #5 and added the needs-you label to #5" report build 5 failure
wrote "report build: comments on the issue" '^POST repos/o/app/issues/5/comments body=\*\*\[autoship\]\*\* @o The build job for this issue failed before opening a pull request'
wrote "report build: adds the hold label and removes the go label" '^POST repos/o/app/issues/5/labels labels\[\]=needs-you$'; grep -q '^DELETE repos/o/app/issues/5/labels/claude$' log || { echo "FAIL report build: go label not removed"; fail=1; }
base rb-pr;     echo "$open_pr" >${R}__pulls@state=open.json; is "report build: nothing when a pull request is open (autoship goes on from there)" 0 "check: issue #5 is closed, waiting" report build 5 failure; wrote "report build: with a pull request writes nothing" ""
base rb-apierr; rm ${R}__issues__5.json; is "report build: exit 3 when GitHub cannot be reached" 3 "" report build 5 failure
exit $fail
