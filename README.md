# autoship-action

English | [日本語](README.ja.md)

Add a label to an issue, and Claude takes it all the way: implements it, opens a pull request, answers the review,
fixes failing tests, merges when it is safe, and reports back on the issue. Everything runs in GitHub Actions with
[anthropics/claude-code-action](https://github.com/anthropics/claude-code-action), which posts implementation and review updates as `claude[bot]`. The failure notification uses the workflow token (normally `github-actions[bot]`).

```
issue + label "claude"
  └─ build    Claude implements the issue and opens a pull request
       └─ your review workflow (/code-review) and test workflow run
            ├─ rerun    a failed test (first time) → reruns the failed jobs of that workflow run once, without Claude
            └─ steward  the gate checks the pull request (outside Claude), then Claude
                          ok      → merges and reports on the issue
                          Important finding / failed test again → fixes and pushes (up to 4 commits), and the loop repeats
                          anything else → stops and mentions you on the issue (label "needs-you")
  └─ check    only when build or steward did not finish (failed, timed out, cancelled): mentions you on the issue
```

Only one issue is worked on at a time per repository. When Claude finishes or hands an issue to a person, it starts the next labelled issue. If the separate check job reports a failure, restart the queue by removing and re-adding the go label on a waiting issue.

## What decides what

- **The gate** (`bin/gate.sh`) decides whether a pull request may be merged, using only conditions a machine can check:
  the repository's `AGENTS.md` allows automatic merging, no file that sets rules or permissions is touched
  (`AGENTS.md`, `CLAUDE.md`, `REVIEW.md`, `.claude/`, `.github/workflows/`), reported checks have no failures, the review ran on the latest
  commit, and it has no Important findings. It runs outside Claude; Claude only sees its one-line result.
- **Claude** does the parts that need judgement: implementing, deciding whether a finding is right, finding the cause of a
  failing test, and writing reports.
- **The check** (`bin/check.sh`) keeps an issue from stopping silently. After Claude finishes, it looks at whether something
  moved (a pull request or a question after build; merged, a fix pushed or handed to you after
  steward) and fails the job if nothing did. A separate job then tells you on the issue when build or steward did not
  finish. It also runs outside Claude, so it still works when Claude's token has expired.
- **Your repository** decides how to test (`AGENTS.md`), what the review looks for (`REVIEW.md`), and where jobs run.

autoship is a GitHub Action. Pin a version (`@v1`, or a commit SHA for the strictest setup); new versions are
listed in the [releases](../../releases).

## Set up a repository

1. Install the [Claude GitHub App](https://github.com/apps/claude) on the repository and add the secret
   `CLAUDE_CODE_OAUTH_TOKEN` (`claude setup-token`).
2. Copy [`examples/autoship.yml`](examples/autoship.yml) and [`examples/review.yml`](examples/review.yml) to
   `.github/workflows/`, and edit the lines marked `EDIT` (runner, workflow names).
   - For the jobs that run Claude (`build`, `steward` and the review), a self-hosted runner is recommended: jobs can be
     long, and it does not use hosted minutes. Make sure `gh` is on its PATH.
   - The jobs that do not run Claude (`rerun`, `check`) run on `ubuntu-latest` in the example. They have write
     permissions (`rerun`: `actions: write`; `check`: issues and pull requests), and a runner that keeps its files
     between jobs would let something Claude left behind use them. In a private repository they use hosted minutes;
     they are short, and run only when a review or test failed (`rerun`) or when build or steward did not finish (`check`).
   - If you cannot use GitHub-hosted runners, set `jobs.rerun.runs-on` and `jobs.check.runs-on` in your workflow to a
     runner that shares nothing with the runner Claude uses: another machine, or an environment that is created fresh
     for each job. Another label on the same machine and user account does not separate them. The `rerun` job prints a
     warning whenever it runs on a self-hosted runner; it cannot tell the two kinds apart, so ignore the warning if
     yours is created fresh for each job.
3. Add this line to `AGENTS.md` if autoship may merge on its own (without it, autoship stops before merging and asks you):
   ```
   - autoship-merge: allow
   ```
   Also write how to run the tests there, for example `.github/scripts/test.sh`.
   If a test must run before every merge, make its check required in the target branch’s protection rules or ruleset.
   The gate requires the named review to succeed. For other checks it inspects the results GitHub reports. A test workflow that never starts produces no check for the gate to inspect.
4. Create the labels `claude` (go) and `needs-you` (waiting for a person).

What the check cannot see: a job that never starts (your runner is offline), a review workflow that never runs, and a
steward job that breaks right after it pushed a commit no workflow runs for (a `[skip ci]` style marker), since nothing of
autoship runs then. If autoship is quiet for longer than your jobs take, look at the Actions tab.

Claude's token (`claude[bot]`) is only issued for a workflow whose content matches the default branch, so merge the workflow
files before trying it.

## Settings

Inputs of `dzfl/autoship-action` (set them with `with:` in every job):

| Input | Default | Meaning |
|---|---|---|
| `job` | (required) | `build`, `rerun`, `steward` or `check` |
| `claude_code_oauth_token` | (required for `build` and `steward`) | Claude Code OAuth token |
| `result` | none | `check` only: the result of the build or steward job (`needs.<job>.result`) |
| `checked_head` | none | `check` only: pass the steward job’s `checked_head` output as shown in the example workflow. If the output is missing and the PR head differs from the event, the check only comments; if it is missing and the pull request is already merged or closed, the check says nothing (that job stopped before the gate ran). |
| `model` | `opus` | model for Claude |
| `merge_marker` | `^(- )?autoship-merge: allow[[:space:]]*$` | the line in `AGENTS.md` that allows automatic merging |
| `review_check` | `claude-review` | name of the review job |
| `review_bot` | `claude[bot]` | who posts review findings |
| `label` | `claude` | go label |
| `hold_label` | `needs-you` | label that means "waiting for a person" |
| `notify` | the repository owner | who to mention when autoship stops |
| `related_token` | none | read token to clone the repositories listed in `.github/related-repos` into `~/repos/<name>` |
| `github_token` | `github.token` | token used outside Claude (finding pull requests, the gate, rerunning failed jobs once, the check). Only the `rerun` job needs `actions: write`; it has a job of its own because Claude's environment gets the token of the job it runs in |

Claude writes in the language the issue is written in.

## Files

| Path | What it is |
|---|---|
| `action.yml` | the action: prepares the job, runs Claude, shows denied tool calls, checks that something moved |
| `bin/prepare.sh` | prepares a job: checks whether another pull request is in progress, runs the gate, builds the prompt and the allowed tools |
| `bin/gate.sh` | the gate |
| `bin/check.sh` | the check: fails a job that left nothing behind, and tells a person when a job did not finish |
| `bin/next.sh` | starts the next labelled issue |
| `bin/issue-footer.jq`, `bin/urlencode.sh` | shared by the scripts: which issue a pull request belongs to, and label names in URLs |
| `bin/denials.sh` | prints the tool calls Claude was not allowed to make (the action hides its output by default) |
| `prompts/` | instructions for Claude (build, steward) |
| `examples/` | workflow files to copy |
| `tests/` | tests (`for t in tests/*.test.sh; do bash "$t"; done`) |

## License

MIT
