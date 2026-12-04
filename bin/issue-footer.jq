# The build prompt puts the owning issue on the final nonblank line of the PR body.
def issue_footer:
  (.body // "") |
  [capture("(?:^|\\n)[ \\t]*Closes[ \\t]+#(?<issue>[1-9][0-9]*)[ \\t\\r\\n]*\\z"; "i").issue] |
  first // "";
