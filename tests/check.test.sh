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
unset CHECKED_HEAD
export EVENT_HEAD=$H
unset FAILED_JOBS

# Issue 5 has the go label and no pull request; pull request 7 (branch x) is open on the commit the gate checked
base() {
  export FAKE_GH=$tmp/$1; rm -rf "$FAKE_GH"; mkdir -p "$FAKE_GH"; cd "$FAKE_GH"
  echo '{"state":"open","labels":[{"name":"claude"}]}' >${R}__issues__5.json
  echo '[]' >${R}__pulls@state=open.json
  echo '{"state":"open","head":{"sha":"'$H'"},"labels":[]}' >${R}__pulls__7.json
  echo '{"total_count":1,"check_runs":[{"name":"test","status":"completed","conclusion":"failure"}]}' >${R}__commits__${H}__check-runs.json
  echo '[{"number":7,"head":{"sha":"abc1234567"},"labels":[],"body":"Summary\r\n\r\nCloses #5"}]' >"${R}__pulls@state=open&head=o:x.json"
  echo '[]' >"${R}__pulls@state=closed&head=o:x&sort=updated&direction=desc.json"
  # The jobs of this run: one was skipped, the other was cancelled while it ran (a timeout looks the same)
  echo '{"jobs":[{"name":"build","conclusion":"skipped","steps":[]},{"name":"steward","conclusion":"cancelled","steps":[{"name":"Set up job"}]},{"name":"check","conclusion":null,"steps":[{"name":"Set up job"}]}]}' >${R}__actions__runs__100__jobs.json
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
base vs-rerun
echo '{"run_id":42,"run_attempt":1,"name":"test"}' >${R}__actions__jobs__17.json
echo '{"run_attempt":2}' >${R}__actions__runs__42.json
echo '{"jobs":[{"name":"test","status":"completed"}]}' >${R}__actions__runs__42__attempts__2__jobs.json
reason='refuse: checks failed (test (failure))'
FAILED_JOBS=17 is "verify steward: sees a fast rerun of the failed job" 0 "" verify steward 7 "$H" "$reason"
echo '{"jobs":[{"name":"other"}]}' >${R}__actions__runs__42__attempts__2__jobs.json
FAILED_JOBS=17 is "verify steward: retry of a different job in the run does not count" 1 "error:" verify steward 7 "$H" "$reason"
json ${R}__commits__${H}__check-runs.json 'd["check_runs"].append({"status":"queued","name":"other"})'
is "verify steward: unrelated check cannot excuse a missing handoff" 1 "error:" verify steward 7 "$H" "refuse: AGENTS.md"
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
base rs-footer
json "${R}__pulls@state=open&head=o:x.json" 'd[0]["body"]="Earlier: Closes #12\r\n\r\nCloses #5\r\n\r\n"'
is "report uses the final issue footer" 0 "check: told @o on #5" report steward x failure
wrote "report dequeues the issue named in the footer" '^DELETE repos/o/app/issues/5/labels/claude$'
base rs-trailer
json "${R}__pulls@state=open&head=o:x.json" 'd[0]["body"]="Summary\n\nCloses #5\n\n\U0001F916 Generated with [Claude Code](https://claude.com/claude-code)\n"'
is "report: a line added after the footer does not hide the issue" 0 "check: told @o on #5" report steward x failure
base rs-two
json "${R}__pulls@state=open&head=o:x.json" 'd[0]["body"]="Closes #12\n\ntext\n\ncloses #5  \r\n"'
is "report: the last footer line wins" 0 "check: told @o on #5" report steward x failure
base rs-signed-after-example
json "${R}__pulls@state=open&head=o:x.json" 'd[0]["body"]="```markdown\r\nCloses #12\r\n```\r\n\r\nCloses #5\r\n\r\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\r\n"'
is "signed footer after a code example reports to its issue" 0 "check: told @o on #5" report steward x failure
wrote "signed footer dequeues only the intended issue" '^DELETE repos/o/app/issues/5/labels/claude$'
for body in 'Example:\n```markdown\nCloses #12\n```' 'Example:\n~~~~\n~~~\nCloses #12' '    Closes #12' 'See Closes #12 above'; do
  base rs-example
  BODY="$body" json "${R}__pulls@state=open&head=o:x.json" 'import os; d[0]["body"]=os.environ["BODY"].replace("\\n","\n")'
  is "a footer only in a code block or inside a sentence reports to the PR ($body)" 0 "check: told @o on #7" report steward x failure
  if grep -q '^DELETE' log; then echo "FAIL example dequeued an issue"; fail=1; fi
done
for tail in '_Generated by [Claude Code](https://claude.ai/code/session_01)_' 'Generated with Claude Code' 'Example:\n```\nCloses #12\n```' 'More details'; do
  base rs-tail
  BODY="Summary\n\nCloses #5\n\n$tail" json "${R}__pulls@state=open&head=o:x.json" 'import os; d[0]["body"]=os.environ["BODY"].replace("\\n","\n")'
  is "lines after the footer do not hide the issue ($tail)" 0 "check: told @o on #5" report steward x failure
done
base rs-prose
json "${R}__pulls@state=open&head=o:x.json" 'd[0]["body"]="The template said Closes #12"'
is "an inline reference alone reports to the PR" 0 "check: told @o on #7" report steward x failure
if grep -q '^DELETE' log; then echo "FAIL inline reference dequeued an issue"; fail=1; fi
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

# report: a job cancelled while it ran (or timed out) is told; one cancelled before it started is skipped
base rc-ran;    is "report steward: tells a person when the job was cancelled after it started" 0 "check: told @o" report steward x cancelled
wrote "report: a cancelled job is described as cancelled or timed out" '@o The steward job for pull request #7 was cancelled or timed out: '
base rc-queued; json ${R}__actions__runs__100__jobs.json 'd["jobs"][1]["steps"]=[]'; is "report steward: nothing when the job was cancelled before it started" 0 "check: the steward job was cancelled before it started" report steward x cancelled
wrote "report steward: cancelled before the start writes nothing" ""
base rc-build;  json ${R}__actions__runs__100__jobs.json 'd["jobs"][0].update(conclusion="cancelled"); d["jobs"][1].update(conclusion="skipped")'
is "report build: nothing when the job was cancelled before it started (the issue keeps its go label)" 0 "check: the build job was cancelled before it started" report build 5 cancelled
wrote "report build: cancelled before the start writes nothing" ""
json ${R}__actions__runs__100__jobs.json 'd["jobs"][0]["steps"]=[{"name":"Set up job"}]'
is "report build: tells a person when the job was cancelled after it started" 0 "check: told @o on #5 and added the needs-you label to #5" report build 5 cancelled
base rc-api;    rm ${R}__actions__runs__100__jobs.json; is "report: exit 3 when the jobs of the run cannot be read" 3 "" report steward x cancelled
wrote "report: unreadable jobs write nothing" ""

base rs-push
json "${R}__pulls@state=open&head=o:x.json" 'd[0]["head"]["sha"]="feedface00"'
CHECKED_HEAD=$H is "report: a failed steward cannot hold a newer commit" 0 "check: pull request #7 has moved" report steward x failure
wrote "report: newer commit keeps its labels" ""
is "report: missing steward output and a different event head notify the owner" 0 "check: told @o on #5" report steward x failure
if grep -q '/labels' log; then echo "FAIL missing output changed labels"; fail=1; fi

# report build: comment on the issue, hold it, take it out of the queue
base rs-label; out=$(AUTOSHIP_LABEL='自動 go' bash "$check" report steward x failure 2>/dev/null)
wrote "report: a go label with spaces and non-ASCII characters is encoded in the URL" '^DELETE repos/o/app/issues/5/labels/%E8%87%AA%E5%8B%95%20go$'
base rb-fail;   GITHUB_EVENT_NAME=issues is "report build: tells a person when the job failed" 0 "check: told @o on #5 and added the needs-you label to #5" report build 5 failure
wrote "report build: comments on the issue" '^POST repos/o/app/issues/5/comments body=\*\*\[autoship\]\*\* @o The build job for this issue failed before opening a pull request'
wrote "report build: adds the hold label and removes the go label" '^POST repos/o/app/issues/5/labels labels\[\]=needs-you$'; grep -q '^DELETE repos/o/app/issues/5/labels/claude$' log || { echo "FAIL report build: go label not removed"; fail=1; }
base rb-pr;     echo "$open_pr" >${R}__pulls@state=open.json; is "report build: nothing when a pull request is open (autoship goes on from there)" 0 "check: issue #5 is closed, waiting" report build 5 failure; wrote "report build: with a pull request writes nothing" ""
base rb-apierr; rm ${R}__issues__5.json; is "report build: exit 3 when GitHub cannot be reached" 3 "" report build 5 failure
base rb-delete
touch "DELETE_${R}__issues__5__labels__claude.fail"
is "report: deletion failed with go still present" 3 "" report build 5 failure
if grep -q 'labels\[\]=needs-you' log; then echo "FAIL premature hold"; fail=1; fi
json ${R}__issues__5.json 'd["labels"]=[]'
is "report: a retry completes when go is already absent" 0 "check: told @o" report build 5 failure
base queue
echo '[{"head":{"ref":"claude/task"},"labels":[{"name":"needs input"}],"body":"Example: Closes #5\n\nCloses #12"}]' >${R}__pulls@state=open.json
is "build verification ignores earlier references" 1 "error:" verify build 5
echo '[{"head":{"ref":"claude/task"},"labels":[],"body":"Summary\n\nCloses #5\n\nGenerated with Claude Code"}]' >${R}__pulls@state=open.json
is "verify build: fine when a line follows the footer" 0 "" verify build 5
echo '[{"head":{"ref":"claude/task"},"labels":[{"name":"needs input"}],"body":"Example: Closes #5\n\nCloses #12"}]' >${R}__pulls@state=open.json
echo '[{"number":12,"labels":[]},{"number":3,"labels":[{"name":"needs input"}]},{"number":5,"labels":[]}]' >"${R}__issues@state=open&labels=ship%20it&sort=created&direction=asc.json"
if AUTOSHIP_LABEL='ship it' AUTOSHIP_HOLD_LABEL='needs input' bash "$here/../bin/next.sh" o/app &&
   grep -Fxq 'DELETE repos/o/app/issues/5/labels/ship%20it' log &&
   grep -Fxq 'POST repos/o/app/issues/5/labels labels[]=ship it' log; then
  echo "ok   queue uses configured labels and skips only the issue owned by the open PR or on hold"
else echo "FAIL custom queue labels or issue footer"; fail=1; fi
base queue-busy
echo '[{"head":{"ref":"claude/task"},"labels":[],"body":"Closes #12"},{"head":{"ref":"claude/held"},"labels":[{"name":"needs-you"}],"body":"Closes #5"}]' >${R}__pulls@state=open.json
out=$(bash "$here/../bin/next.sh" o/app 2>&1); [ "$out" = "next: a pull request is still in progress" ] && echo "ok   queue: starts nothing while a pull request is in progress" || { echo "FAIL queue busy -> $out"; fail=1; }
wrote "queue: in progress writes nothing" ""
base queue-idle
echo '[{"head":{"ref":"claude/held"},"labels":[{"name":"needs-you"}],"body":"Closes #5"},{"head":{"ref":"other"},"labels":[],"body":"Closes #9"}]' >${R}__pulls@state=open.json
echo '[{"number":5,"labels":[{"name":"claude"}]},{"number":9,"labels":[{"name":"claude"}]}]' >"${R}__issues@state=open&labels=claude&sort=created&direction=asc.json"
out=$(bash "$here/../bin/next.sh" o/app 2>&1); [ "$out" = "next: started #9" ] && echo "ok   queue: skips the issue of a held pull request and starts the next one" || { echo "FAIL queue idle -> $out"; fail=1; }
echo '[]' >${R}__pulls@state=open.json; echo '[]' >"${R}__issues@state=open&labels=claude&sort=created&direction=asc.json"
out=$(bash "$here/../bin/next.sh" o/app 2>&1); [ "$out" = "next: nothing to start" ] && echo "ok   queue: nothing to start without pull requests and issues" || { echo "FAIL queue empty -> $out"; fail=1; }
exit $fail
