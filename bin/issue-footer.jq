# The issue a pull request belongs to: the last line of its body that is only "Closes #<number>".
# The build prompt ends the body with that line; Claude Code may add a line of its own after it.
def issue_footer:
  [(.body // "") | split("\n")[] | capture("^[ \\t]*Closes[ \\t]+#(?<issue>[1-9][0-9]*)[ \\t\\r]*$"; "i").issue] |
  last // "";
