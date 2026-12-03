# skill-autoship

Add a label to an issue, and Claude takes it all the way: implements it, opens a pull request, answers the review,
fixes failing tests, merges when it is safe, and reports back on the issue. Everything runs in GitHub Actions with
[anthropics/claude-code-action](https://github.com/anthropics/claude-code-action), and everything is posted as `claude[bot]`.

```
issue + label "claude"
  └─ build    Claude implements the issue and opens a pull request
       └─ your review workflow (/code-review) and test workflow run
            └─ steward  the gate checks the pull request (outside Claude), then Claude
                          ok      → merges and reports on the issue
                          Important finding / failed test → fixes and pushes (up to 4 commits), and the loop repeats
                          anything else → stops and mentions you on the issue (label "needs-you")
```

Only one issue is worked on at a time per repository. When one finishes or stops, the next labelled issue starts.

## What decides what

- **The gate** (`bin/gate.sh`) decides whether a pull request may be merged, using only conditions a machine can check:
  the repository's `AGENTS.md` allows automatic merging, no file that sets rules or permissions is touched
  (`AGENTS.md`, `CLAUDE.md`, `REVIEW.md`, `.claude/`, `.github/workflows/`), all checks passed, the review ran on the latest
  commit, and it has no Important findings. It runs outside Claude; Claude only sees its one-line result.
- **Claude** does the parts that need judgement: implementing, deciding whether a finding is right, finding the cause of a
  failing test, and writing reports.
- **Your repository** decides how to test (`AGENTS.md`), what the review looks for (`REVIEW.md`), and where jobs run.

The instructions and scripts live here and are fetched on every run, so improvements reach every repository that uses
autoship without changing its workflow file.

## Set up a repository

1. Install the [Claude GitHub App](https://github.com/apps/claude) on the repository and add the secret
   `CLAUDE_CODE_OAUTH_TOKEN` (`claude setup-token`).
2. Copy [`examples/autoship.yml`](examples/autoship.yml) and [`examples/review.yml`](examples/review.yml) to
   `.github/workflows/`, and edit the lines marked `EDIT` (runner, workflow names). A self-hosted runner is recommended:
   jobs can be long, and it does not use hosted minutes.
3. Add this line to `AGENTS.md` if autoship may merge on its own (without it, autoship stops before merging and asks you):
   ```
   - autoship-merge: allow
   ```
   Also write how to run the tests there, for example `.github/scripts/test.sh`.
4. Create the labels `claude` (go) and `needs-you` (waiting for a person).

Claude's token (`claude[bot]`) is only issued for a workflow whose content matches the default branch, so merge the workflow
files before trying it.

## Settings

Set these as `env` in `autoship.yml`:

| Variable | Default | Meaning |
|---|---|---|
| `AUTOSHIP_REF` | `main` | branch or tag of this repository to use |
| `AUTOSHIP_MODEL` | `opus` | model for Claude |
| `AUTOSHIP_MERGE_MARKER` | `^(- )?autoship-merge: allow[[:space:]]*$` | the line in `AGENTS.md` that allows automatic merging |
| `AUTOSHIP_REVIEW_CHECK` | `claude-review` | name of the review job |
| `AUTOSHIP_REVIEW_BOT` | `claude[bot]` | who posts review findings |
| `AUTOSHIP_LABEL` | `claude` | go label |
| `AUTOSHIP_HOLD_LABEL` | `needs-you` | label that means "waiting for a person" |
| `AUTOSHIP_NOTIFY` | the repository owner | who to mention when autoship stops |
| `AUTOSHIP_RELATED_TOKEN` | none | read token to clone the repositories listed in `.github/related-repos` into `~/repos/<name>` |

Claude writes comments in the language the issue is written in.

## Files

| Path | What it is |
|---|---|
| `bin/prepare.sh` | prepares a job: checks whether another pull request is in progress, runs the gate, builds the prompt and the allowed tools |
| `bin/gate.sh` | the gate |
| `bin/next.sh` | starts the next labelled issue |
| `bin/denials.sh` | prints the tool calls Claude was not allowed to make (the action hides its output by default) |
| `prompts/` | instructions for Claude (build, steward) |
| `examples/` | workflow files to copy |
| `tests/` | tests (`bash tests/gate.test.sh`) |

## License

MIT
