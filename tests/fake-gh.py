#!/usr/bin/env python3
# Fake gh for tests (only `gh api`). Tests put it first on PATH.
# Responses come from files under $FAKE_GH. The file name is the API path (before ?) with / replaced by __.
# If the query has conditions other than per_page, page and ref, append @ and the conditions (a=1&b=2):
#   <name>.json  JSON response, passed through jq when --jq is given. Pages after the first are empty ([] or empty check_runs)
#   <name>.raw   content when Accept asks for raw. Missing means 404
#   missing      404
# Writes (-X PUT, POST, PATCH, DELETE) append "METHOD path values…" to $FAKE_GH/log and return
# $FAKE_GH/<METHOD>_<name>.json if present, else {}. If $FAKE_GH/<METHOD>_<name>.fail exists, the write fails with 422.
import json, os, re, subprocess, sys

d = os.environ["FAKE_GH"]
a = sys.argv[1:]
if not a or a[0] != "api":
    sys.exit("fake gh: only api is supported")
a = a[1:]
method, path, jq, raw, fields = "GET", None, None, False, []
i = 0
while i < len(a):
    x = a[i]
    if x == "-X":
        method = a[i + 1]; i += 2
    elif x == "--jq":
        jq = a[i + 1]; i += 2
    elif x == "-H":
        raw = raw or "raw" in a[i + 1]; i += 2
    elif x in ("-f", "-F"):
        fields.append(a[i + 1]); i += 2
    elif x in ("--silent", "--paginate"):
        i += 1
    elif x.startswith("-"):
        sys.exit("fake gh: unknown option " + x)
    else:
        path = x; i += 1
base, _, query = path.partition("?")
rest = "&".join(q for q in query.split("&") if q and q.split("=")[0] not in ("per_page", "page", "ref"))
name = base.replace("/", "__") + ("@" + rest if rest else "")
page = int((re.search(r"(?:^|&)page=(\d+)", query) or [0, "1"])[1])

if method != "GET":
    with open(os.path.join(d, "log"), "a") as f:
        f.write(" ".join([method, base] + fields) + "\n")
    if os.path.exists(os.path.join(d, f"{method}_{name}.fail")):
        sys.stderr.write("gh: Unprocessable (HTTP 422)\n"); sys.exit(1)
    p = os.path.join(d, f"{method}_{name}.json")
    body = open(p).read() if os.path.exists(p) else "{}"
elif raw:
    p = os.path.join(d, name + ".raw")
    if not os.path.exists(p):
        sys.stderr.write("gh: Not Found (HTTP 404)\n"); sys.exit(1)
    sys.stdout.write(open(p).read()); sys.exit(0)
else:
    p = os.path.join(d, name + ".json")
    if not os.path.exists(p):
        sys.stderr.write("gh: Not Found (HTTP 404)\n"); sys.exit(1)
    data = json.load(open(p))
    if page > 1:
        data = {**data, "check_runs": []} if isinstance(data, dict) and "check_runs" in data else [] if isinstance(data, list) else data
    body = json.dumps(data)

if jq:
    r = subprocess.run(["jq", "-r", jq], input=body, capture_output=True, text=True)
    sys.stdout.write(r.stdout); sys.stderr.write(r.stderr); sys.exit(r.returncode)
if "--silent" not in a:
    sys.stdout.write(body + "\n")
