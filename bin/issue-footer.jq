# Read the final content line, allowing Claude Code's optional signature after it.
def issue_footer:
  def signature:
    test("^(🤖 )?Generated with (Claude Code|\\[Claude Code\\]\\(https://claude\\.com/claude-code\\))$");
  (.body // "") | split("\n") | map(sub("[ \\t\\r]+$"; "") | select(length > 0)) |
  if (last // "" | signature) then .[:-1] else . end |
  (last // "") as $footer |
  if ($footer | test("^ {0,3}Closes[ \\t]+#[1-9][0-9]*$"; "i")) then
    # A fence can extend to the end of the body without a closing delimiter.
    reduce .[:-1][] as $line (null;
      if . == null then
        ([$line | capture("^ {0,3}(?:(?<backticks>`{3,})[^`]*|(?<tildes>~{3,}).*)$") | (.backticks // .tildes)] | first)
      else
        . as $open | ($line | sub("^ {0,3}"; "")) as $end |
        if ($end | startswith($open)) and ($end | gsub($open[0:1]; "") == "") then null else . end
      end) |
    if . == null then ($footer | split("#") | last) else "" end
  else "" end;
