# The issue a pull request belongs to: the last line of its body that is only "Closes #<number>" and is not inside
# a code block. The build prompt ends the body with that line. Lines after it do not matter: Claude Code may add a
# signature there, and its wording varies.
def issue_footer:
  reduce ((.body // "") | split("\n")[] | sub("[ \\t\\r]+$"; "")) as $line ({fence: null, issue: ""};
    if .fence == null then
      # A fence opens a code block. It can run to the end of the body without a closing line.
      ([$line | capture("^ {0,3}(?:(?<backticks>`{3,})[^`]*|(?<tildes>~{3,}).*)$") | (.backticks // .tildes)] | first) as $open |
      if $open != null then .fence = $open
      elif ($line | test("^ {0,3}Closes[ \\t]+#[1-9][0-9]*$"; "i")) then .issue = ($line | split("#") | last)
      else . end
    else
      .fence as $open | ($line | sub("^ {0,3}"; "")) as $end |
      if ($end | startswith($open)) and ($end | gsub($open[0:1]; "") == "") then .fence = null else . end
    end) |
  .issue;
