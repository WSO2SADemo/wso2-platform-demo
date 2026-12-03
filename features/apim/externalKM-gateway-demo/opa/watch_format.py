# Formats OPA decision-log lines (stdin) as one line per decision (classic and Platform gateway inputs).
import sys, json, base64
GREEN, RED, DIM, RESET = "\033[32m", "\033[31m", "\033[2m", "\033[0m"
def jwt_claims(tok):
    try:
        p = tok.split(".")[1]; return json.loads(base64.urlsafe_b64decode(p + "=" * (-len(p) % 4)))
    except Exception:
        return {}
for line in sys.stdin:
    try:
        d = json.loads(line)
    except Exception:
        continue
    if d.get("msg") != "Decision Log":
        continue
    i = d.get("input") or {}; a = i.get("apiContext") or {}
    res = d.get("result"); ok = res is True or (isinstance(res, dict) and res.get("allow"))
    c = jwt_claims(a.get("accessToken") or "")
    print("%s  %s  %-5s %-40s user=%s  scopes=%s  %sapi=%s id=%s%s" % (
        d.get("time", "")[11:19], GREEN + "ALLOW" + RESET if ok else RED + "DENY " + RESET,
        i.get("method") or i.get("requestMethod", "?"), i.get("path") or i.get("electedResource", "?"),
        c.get("sub") or a.get("username", "-"), c.get("scope") or a.get("scopes", "-"),
        DIM, a.get("apiName", "-"), d.get("decision_id", "")[:8], RESET), flush=True)
