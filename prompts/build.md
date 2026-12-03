Finish issue #{{ISSUE}} in {{REPO}}. Read the issue and all of its comments first.

Write every comment, pull request and commit message in the language the issue is written in. The readers may not be engineers: say in plain words what changes for the people who use it.

- Follow this repository's AGENTS.md (and CLAUDE.md). Implement the change and run the tests it names.
- If the issue and the existing specification do not decide what users should see, or the change needs an approval that has not been given, do not implement it. Instead:
  1. Post a question on the issue that starts with "**[Coder]** @{{NOTIFY}}". Make it answerable without reading code. When there are choices, list them with a recommendation. End by asking them to answer in a comment and then add the `{{LABEL}}` label again.
  2. Run `gh issue edit {{ISSUE}} --add-label {{HOLD_LABEL}} --remove-label {{LABEL}}` and `bash .autoship/bin/next.sh {{REPO}}`, and stop.
- When the change is ready, commit it, push it, and open a ready (not draft) pull request with `gh pr create`. Use the repository's pull request template if it has one, and end the body with "Closes #{{ISSUE}}".
- Do not run /code-review yourself. A separate workflow reviews the pull request.
- Write multi-line bodies (pull requests, comments) with the Write tool to `.autoship-body.md` and pass them with `--body-file .autoship-body.md`. Commands with line breaks inside `--body` are not allowed. That file is never committed.
