#!/usr/bin/env bash
# bash tests/gate.test.sh — checks that bin/gate.sh prints ok, wait or refuse for each situation.
# GitHub is replaced by a fake gh (tests/fake-gh.py); the responses are set up per case below.
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
gate=$here/../bin/gate.sh
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"; printf '#!/bin/sh\nexec python3 "%s/fake-gh.py" "$@"\n' "$here" >"$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
PATH="$tmp/bin:$PATH"
unset AUTOSHIP_MERGE_MARKER AUTOSHIP_REVIEW_CHECK AUTOSHIP_REVIEW_BOT AUTOSHIP_HOLD_LABEL
fail=0
R=repos__o__app
H=abc1234567

# A pull request that may be merged
base() {
  export FAKE_GH=$tmp/$1; rm -rf "$FAKE_GH"; mkdir -p "$FAKE_GH"; cd "$FAKE_GH"
  echo '{"state":"open","draft":false,"head":{"sha":"'$H'"},"base":{"ref":"main"},"labels":[]}' >${R}__pulls__7.json
  printf '# app\n\n- autoship-merge: allow\n' >${R}__contents__AGENTS.md.raw
  echo '[{"filename":"src/a.js"},{"filename":"README.md"}]' >${R}__pulls__7__files.json
  echo '[{"type":"file","path":".github/workflows/ci.yml"},{"type":"file","path":".github/workflows/claude-code-review.yml"}]' >${R}__contents__.github__workflows.json
  echo 'run: test' >${R}__contents__.github__workflows__ci.yml.raw
  echo "prompt: '/code-review medium --comment 7'" >${R}__contents__.github__workflows__claude-code-review.yml.raw
  echo '{"total_count":2,"check_runs":[{"name":"test","status":"completed","conclusion":"success","started_at":"2026-12-02T10:00:00Z"},{"name":"claude-review","status":"completed","conclusion":"success","started_at":"2026-12-02T10:00:05Z"}]}' >${R}__commits__${H}__check-runs.json
  echo '{"state":"pending","total_count":0}' >${R}__commits__${H}__status.json
  echo '{"commit":{"message":"fix\n\n[skip test]"}}' >${R}__commits__${H}.json # [skip test] only skips tests in some repos; it does not stop the gate
  echo '[{"user":{"login":"claude[bot]"},"in_reply_to_id":null,"original_commit_id":"old0000","body":"Important: on an older commit"},{"user":{"login":"claude[bot]"},"in_reply_to_id":null,"original_commit_id":"'$H'","body":"Nit: minor"}]' >${R}__pulls__7__comments.json
  echo '[{"user":{"login":"claude[bot]"},"created_at":"2026-12-02T09:00:00Z","body":"**Important** summary of an earlier review"}]' >${R}__issues__7__comments.json
}
json() { python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); exec(sys.argv[2]); json.dump(d,open(p,"w"))' "$@"; }

is() { # <name> <expected exit code> <expected start of output>
  local out rc=0
  out=$(bash "$gate" o/app 7 2>/dev/null) || rc=$?
  if [ "$rc" = "$2" ] && [[ $out == "$3"* ]]; then echo "ok   $1"
  else echo "FAIL $1 -> exit $rc, output: $out"; fail=1; fi
}

base ok;          is "ok when everything is in place (Important on older commits and Nit do not count)" 0 "ok:"
base noallow;     printf '# app\nautoship-merge: deny\n' >${R}__contents__AGENTS.md.raw; is "refuse when AGENTS.md does not allow merging" 1 "refuse: AGENTS.md"
base noagents;    rm ${R}__contents__AGENTS.md.raw; is "refuse when there is no AGENTS.md" 1 "refuse: AGENTS.md"
base marker;      printf '# app\n- merge: yes\n' >${R}__contents__AGENTS.md.raw; out=$(AUTOSHIP_MERGE_MARKER='^- merge: yes$' bash "$gate" o/app 7 2>/dev/null)
[[ $out == ok:* ]] && echo "ok   AUTOSHIP_MERGE_MARKER changes the line to look for" || { echo "FAIL AUTOSHIP_MERGE_MARKER -> $out"; fail=1; }
base prot1;       echo '[{"filename":"docs/REVIEW.md"}]' >${R}__pulls__7__files.json; is "REVIEW.md in a subfolder is protected" 1 "refuse: it changes files"
base prot2;       echo '[{"filename":"x.js","previous_filename":".claude/settings.json"}]' >${R}__pulls__7__files.json; is "renaming a protected file is protected" 1 "refuse: it changes files"
base prot3;       echo '[{"filename":".github/workflows/ci.yml"}]' >${R}__pulls__7__files.json; is "workflows are protected" 1 "refuse: it changes files"
base notprot;     echo '[{"filename":".github/scripts/test.sh"},{"filename":"src/CLAUDE.mdx"}]' >${R}__pulls__7__files.json; is "other .github files and similar names are not protected" 0 "ok:"
base hold;        json ${R}__pulls__7.json 'd["labels"].append({"name":"needs-you"})'; is "refuse with the hold label" 1 "refuse: the pull request has the needs-you label"
base holdlabel;   json ${R}__pulls__7.json 'd["labels"].append({"name":"blocked"})'; out=$(AUTOSHIP_HOLD_LABEL=blocked bash "$gate" o/app 7 2>/dev/null)
[[ $out == "refuse: the pull request has the blocked label"* ]] && echo "ok   AUTOSHIP_HOLD_LABEL changes the hold label" || { echo "FAIL AUTOSHIP_HOLD_LABEL -> $out"; fail=1; }
base draft;       json ${R}__pulls__7.json 'd["draft"]=True'; is "refuse a draft" 1 "refuse: the pull request is a draft"
base closed;      json ${R}__pulls__7.json 'd["state"]="closed"'; is "refuse a closed pull request" 1 "refuse: the pull request is not open"
base noreview;    rm ${R}__contents__.github__workflows__claude-code-review.yml.raw; json ${R}__contents__.github__workflows.json 'd.pop()'; is "refuse without a review workflow" 1 "refuse: there is no review workflow"
base nowf;        rm ${R}__contents__.github__workflows.json; is "refuse without a workflows folder" 1 "refuse: there is no review workflow"
base pending;     json ${R}__commits__${H}__check-runs.json 'd["check_runs"][0].update(status="in_progress",conclusion=None)'; is "wait while checks run" 2 "wait: checks are still running"
base reviewwait;  json ${R}__commits__${H}__check-runs.json 'd["check_runs"].pop()'; is "wait until the review has run" 2 "wait: the review"
base reviewskip;  json ${R}__commits__${H}__check-runs.json 'd["check_runs"][1].update(conclusion="skipped")'; is "refuse when the review was skipped" 1 "refuse: the review"
base cifail;      json ${R}__commits__${H}__check-runs.json 'd["check_runs"][0].update(conclusion="failure")'; is "refuse when a check failed" 1 "refuse: checks failed"
base status;      echo '{"state":"failure","total_count":1}' >${R}__commits__${H}__status.json; is "refuse when the commit status is failure" 1 "refuse: the commit status"
base statuswait;  echo '{"state":"pending","total_count":1}' >${R}__commits__${H}__status.json; is "wait when the commit status is pending" 2 "wait: the commit status"
base important;   json ${R}__pulls__7__comments.json 'd.append({"user":{"login":"claude[bot]"},"in_reply_to_id":None,"original_commit_id":"'$H'","body":"Important: breaks\ndetails"})'; is "refuse with an Important finding on the latest commit" 1 "refuse: the review of the latest commit"
base reply;       json ${R}__pulls__7__comments.json 'd.append({"user":{"login":"claude[bot]"},"in_reply_to_id":5,"original_commit_id":"'$H'","body":"Important: inside a reply"})'; is "Important inside a reply does not count" 0 "ok:"
base human;       json ${R}__pulls__7__comments.json 'd.append({"user":{"login":"o"},"in_reply_to_id":None,"original_commit_id":"'$H'","body":"Important: from a person"})'; is "findings by people do not count (the steward reads them)" 0 "ok:"
base summary;     json ${R}__issues__7__comments.json 'd.append({"user":{"login":"claude[bot]"},"created_at":"2026-12-02T10:01:00Z","body":"Review summary\n**Important**: breaks"})'; is "Important in a summary posted after the review started counts" 1 "refuse: the review of the latest commit"
base own;         json ${R}__issues__7__comments.json 'd.append({"user":{"login":"claude[bot]"},"created_at":"2026-12-02T10:01:00Z","body":"**[Steward]** fixed\nImportant was right"}); d.append({"user":{"login":"claude[bot]"},"created_at":"2026-12-02T10:02:00Z","body":"**Claude finished @o\x27s task**\nImportant: talk"})'; is "Important in autoship's own comments does not count" 0 "ok:"
base skipci;      echo '{"commit":{"message":"fix\n\n[Skip CI]"}}' >${R}__commits__${H}.json; is "refuse right away with a [skip ci] style marker" 1 "refuse: the latest commit abc1234 has a [skip ci]"
base apierr;      rm ${R}__pulls__7__files.json; is "exit 3 when GitHub cannot be reached" 3 ""
# Exercise the gate through the steward, using the same GitHub responses.
base steward
branch_lookup="${R}__pulls@state=open&head=o:example.json"
lookup() { printf '[{"number":7,"head":{"sha":"%s"}}]\n' "$1" >"$branch_lookup"; }
prepare_steward() {
  export GITHUB_OUTPUT="$FAKE_GH/output"
  : >"$GITHUB_OUTPUT"
  GIT_CONFIG_GLOBAL="$FAKE_GH/gitconfig" GITHUB_REPOSITORY=o/app bash "$here/../bin/prepare.sh" steward example
}
git init -q
lookup "$H"
if prepare_steward && grep -Fq -- "--match-head-commit $H" "$GITHUB_OUTPUT"; then
  echo "ok   the merge prompt uses the full SHA checked by the gate"
else echo "FAIL steward merge SHA"; fail=1; fi

if EVENT_HEAD=stale prepare_steward && grep -q '^wait: this event is for an older commit' "$GITHUB_OUTPUT" && ! grep -qx 'run=1' "$GITHUB_OUTPUT"; then
  echo "ok   an event for an older commit waits for the checks on the latest commit"
else echo "FAIL stale workflow event"; fail=1; fi

# The latest commit stops every workflow, so no newer event comes: even an event for an older commit must hand over.
cp ${R}__commits__${H}.json "$tmp/commit.json"; echo '{"commit":{"message":"fix [skip ci]"}}' >${R}__commits__${H}.json
if EVENT_HEAD=stale prepare_steward && grep -q '^refuse: the latest commit abc1234 has a \[skip ci\]' "$GITHUB_OUTPUT" && grep -qx 'run=1' "$GITHUB_OUTPUT"; then
  echo "ok   an event for an older commit still hands over a [skip ci] commit"
else echo "FAIL stale workflow event with [skip ci]"; fail=1; fi
# Report a timeout in this handoff using the SHA emitted by Prepare, while the event still refers to the older commit.
checked=$(sed -n 's/^head=//p' "$GITHUB_OUTPUT")
printf '[{"number":7,"head":{"sha":"%s"},"body":"Closes #5","labels":[]}]\n' "$H" >"$branch_lookup"
echo '{"jobs":[{"conclusion":"cancelled","steps":[{"name":"Prepare"}]}]}' >${R}__actions__runs__100__jobs.json
if GITHUB_RUN_ID=100 GITHUB_REPOSITORY=o/app EVENT_HEAD=stale CHECKED_HEAD="$checked" bash "$here/../bin/check.sh" report steward example cancelled &&
   grep -q '^POST repos/o/app/issues/5/comments' log && grep -Fq 'POST repos/o/app/issues/7/labels labels[]=needs-you' log; then
  echo "ok   a failed handoff reports and holds the commit examined by the gate"
else echo "FAIL failed handoff on a stale event"; fail=1; fi
cp "$tmp/commit.json" ${R}__commits__${H}.json

lookup deadbeef
if prepare_steward && grep -q '^wait: the pull request head changed' "$GITHUB_OUTPUT" && ! grep -qx 'run=1' "$GITHUB_OUTPUT"; then
  echo "ok   a head change between lookup and gate waits for the new checks"
else echo "FAIL steward head changed"; fail=1; fi

# A push lands right after the gate read the pull request. The merge prompt must still name the commit the gate checked.
N=feedface00
mkdir "$tmp/push"
cat >"$tmp/push/gh" <<EOF
#!/bin/sh
python3 "$here/fake-gh.py" "\$@"; rc=\$?
case " \$* " in *" repos/o/app/pulls/7 "*) echo '{"state":"open","draft":false,"head":{"sha":"$N"},"base":{"ref":"main"},"labels":[]}' >"\$FAKE_GH/${R}__pulls__7.json" ;; esac
exit \$rc
EOF
chmod +x "$tmp/push/gh"
base pushed; git init -q; lookup "$H"
if PATH="$tmp/push:$PATH" prepare_steward && grep -Fq -- "--match-head-commit $H" "$FAKE_GH/output" && grep -Fq "\"sha\":\"$N\"" ${R}__pulls__7.json; then
  echo "ok   a push right after the gate's read does not change the SHA in the merge prompt"
else echo "FAIL steward push after gate"; fail=1; fi
base jobids; git init -q; lookup "$H"
json ${R}__commits__${H}__check-runs.json 'd["check_runs"][0].update(conclusion="failure",app={"slug":"github-actions"},details_url="https://github.com/o/app/actions/runs/42/job/17")'
if prepare_steward && grep -qx 'failed_jobs=17' "$GITHUB_OUTPUT"; then
  echo "ok   the gate passes on which Actions jobs failed"
else echo "FAIL missing failed job identity"; fail=1; fi
# The rerun job: a failed job of the run that started it (EVENT_RUN) is rerun once, on its first attempt only. It never
# asks for Claude; "reran=true" tells the workflow to skip the steward job for this event.
prepare_rerun() {
  export GITHUB_OUTPUT="$FAKE_GH/output"
  : >"$GITHUB_OUTPUT"
  GITHUB_REPOSITORY=o/app bash "$here/../bin/prepare.sh" rerun example
}
reran() { grep -qx 'reran=true' "$GITHUB_OUTPUT"; }
rerun_case() { # <name> <attempt> [conclusion of the job]
  base "$1"; lookup "$H"
  json ${R}__commits__${H}__check-runs.json 'd["check_runs"][0].update(conclusion="failure",app={"slug":"github-actions"},details_url="https://github.com/o/app/actions/runs/42/job/17")'
  echo '{"run_id":42,"run_attempt":'"$2"',"conclusion":"'"${3:-failure}"'"}' >${R}__actions__jobs__17.json
}
rerun_case rerun1 1
if EVENT_RUN=42 prepare_rerun >/dev/null && reran && ! grep -qx 'run=1' "$GITHUB_OUTPUT" && grep -qx 'POST repos/o/app/actions/runs/42/rerun-failed-jobs' log && [ ! -e .autoship ]; then
  echo "ok   rerun: a failed job on its first attempt is rerun once, without Claude and without a checkout"
else echo "FAIL first failure rerun"; fail=1; fi
rerun_case rerun2 2
if EVENT_RUN=42 prepare_rerun >/dev/null && ! reran && ! grep -qs 'rerun-failed-jobs' log; then
  echo "ok   rerun: a job that failed again after its rerun is left to the steward"
else echo "FAIL second failure"; fail=1; fi
rerun_case rerundeny 1; : >POST_${R}__actions__runs__42__rerun-failed-jobs.fail
if EVENT_RUN=42 prepare_rerun >/dev/null && ! reran; then
  echo "ok   rerun: when the rerun cannot start (no permission), the steward goes on"
else echo "FAIL rerun refused"; fail=1; fi
# A failure in another run (its workflow may not be listed in autoship.yml, so its end may start nothing) is not rerun.
rerun_case rerunother 1
if EVENT_RUN=99 prepare_rerun >/dev/null && ! reran && ! grep -qs 'rerun-failed-jobs' log; then
  echo "ok   rerun: a failed job of another run is not rerun"
else echo "FAIL rerun of another run"; fail=1; fi
# Failures in both: only the run that started the job is rerun.
rerun_case rerunboth 1
json ${R}__commits__${H}__check-runs.json 'd["check_runs"].append(dict(name="lint",status="completed",conclusion="failure",app={"slug":"github-actions"},details_url="https://github.com/o/app/actions/runs/43/job/18"))'
echo '{"run_id":43,"run_attempt":1,"conclusion":"failure"}' >${R}__actions__jobs__18.json
if EVENT_RUN=42 prepare_rerun >/dev/null && reran && [ "$(grep -c 'rerun-failed-jobs' log)" = 1 ] && grep -qx 'POST repos/o/app/actions/runs/42/rerun-failed-jobs' log; then
  echo "ok   rerun: with failures in two runs, only the run that started the job is rerun"
else echo "FAIL rerun with two runs"; fail=1; fi
# A cancelled job is not rerun (a run cancelled by a newer one would cancel that newer run in turn).
rerun_case reruncancelled 1 cancelled
json ${R}__commits__${H}__check-runs.json 'd["check_runs"][0].update(conclusion="cancelled")'
if EVENT_RUN=42 prepare_rerun >/dev/null && ! reran && ! grep -qs 'rerun-failed-jobs' log; then
  echo "ok   rerun: a cancelled job is not rerun"
else echo "FAIL rerun of a cancelled job"; fail=1; fi
# Nothing is rerun unless the gate says checks failed, or when the pull request is gone.
base rerunok; lookup "$H"
if EVENT_RUN=42 prepare_rerun >/dev/null && ! reran && [ ! -e log ]; then
  echo "ok   rerun: nothing happens when the gate does not say checks failed"
else echo "FAIL rerun without a failure"; fail=1; fi
base rerungone; echo '[]' >"$branch_lookup"
if EVENT_RUN=42 prepare_rerun >/dev/null && ! reran && [ ! -e log ]; then
  echo "ok   rerun: nothing happens when the pull request is gone"
else echo "FAIL rerun without a pull request"; fail=1; fi
# The rerun job has actions: write, so it warns when it runs where an earlier job may have left something behind.
base rerunself; echo '[]' >"$branch_lookup"
if RUNNER_KIND=self-hosted prepare_rerun | grep -q '^::warning title=[^:]*::.*actions: write'; then
  echo "ok   rerun: warns on a self-hosted runner"
else echo "FAIL no warning on a self-hosted runner"; fail=1; fi
base rerunhosted; echo '[]' >"$branch_lookup"
if ! RUNNER_KIND=github-hosted prepare_rerun | grep -q '^::warning'; then
  echo "ok   rerun: does not warn on a GitHub-hosted runner"
else echo "FAIL warning on a GitHub-hosted runner"; fail=1; fi
# The steward job itself never reruns: it has no actions: write, and Claude looks at what is left.
rerun_case stewardfail 1; git init -q
if EVENT_RUN=42 prepare_steward >/dev/null && grep -qx 'run=1' "$GITHUB_OUTPUT" && ! grep -qs 'rerun-failed-jobs' log; then
  echo "ok   steward: a failed job goes to Claude and is not rerun there"
else echo "FAIL steward reran"; fail=1; fi
exit $fail
