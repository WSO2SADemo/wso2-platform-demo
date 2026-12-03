#!/usr/bin/env python3
"""Write the demo presenter's Gmail into a pack's mock backend config.

Usage: scripts/usecase/sync-google-demo-user.py <usecase-id>

credentials.json demoUsers.googleUser (+ googleUserName) is the presenter's own Google account. The mock
backend re-keys its "$googleDemoUser" dataset to that address at start-up (data_mappings.bal init), and
setup-is-identity-resources.sh creates the matching local IS customer that "Sign in with Google" links to.

render-local-config.py never overwrites a file that already exists, so this script upserts the keys into
the rendered use_cases/<id>/mock_<id>_backend/Config.toml and config-map-<id>_backend.yaml every time the
backend is deployed (01-deploy-mock-backend.sh). Only the keys that the pack's Config.toml.tmpl declares
are written. An empty googleUser means the default, rami.desilva@gmail.com; an empty name keeps the
dataset's own name.
Missing files are skipped.
"""
import json
import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
KEYS = {"googleDemoUser": "googleUser", "googleDemoUserName": "googleUserName"}
DEFAULT_USER = "rami.desilva@gmail.com"
COMMENT = "# The demo presenter's Gmail (Google-login customer with demo data; empty = rami.desilva@gmail.com)"


def upsert(text, lines, indent, after=None):
    """Drop old copies of the keys/comment, then insert `lines` (root-level TOML keys)."""
    key_re = "|".join(map(re.escape, KEYS))
    text = re.sub(rf"(?m)^[ \t]*(?:(?:{key_re})[ \t]*=.*|# The demo presenter's Gmail.*)\n", "", text)
    block = "".join(indent + l + "\n" for l in lines)
    if after is not None:                       # YAML: right after the BAL_CONFIG_DATA header
        m = re.search(after, text)
        if not m:
            return None
        return text[:m.end()] + block + text[m.end():]
    m = re.search(r"(?m)^[ \t]*\[", text)       # TOML: root keys go before the first [table]
    if m:
        return text[:m.start()] + block + "\n" + text[m.start():]
    return text.rstrip("\n") + "\n\n" + block if text.strip() else block


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    uc = sys.argv[1]
    bdir = REPO / "use_cases" / uc / f"mock_{uc}_backend"
    tmpl = bdir / "Config.toml.tmpl"
    if not tmpl.exists():
        sys.exit(f"[ERROR] no {tmpl}")
    declared = [k for k in KEYS if re.search(rf"(?m)^{k}\s*=", tmpl.read_text())]
    if not declared:
        print(f"[INFO]  {uc}: backend has no googleDemoUser configurable, nothing to sync")
        return
    creds = json.loads((REPO / "credentials.json").read_text())
    demo = creds.get("demoUsers") or {}
    vals = {k: (demo.get(KEYS[k]) or "").strip() for k in declared}
    vals["googleDemoUser"] = vals.get("googleDemoUser", "").lower() or DEFAULT_USER
    lines = [COMMENT] + [f"{k} = {json.dumps(vals[k])}" for k in declared]

    for path, kw in ((bdir / "Config.toml", {"indent": ""}),
                     (bdir / f"config-map-{uc}_backend.yaml",
                      {"indent": "    ", "after": r"(?m)^  BAL_CONFIG_DATA: \|\n"})):
        if not path.exists():
            continue
        new = upsert(path.read_text(), lines, **kw)
        if new is not None:
            new = re.sub(r"\n{3,}", "\n\n", new)       # idempotent: no blank lines piling up
        if new is None:
            print(f"[WARN]  {path.relative_to(REPO)}: no BAL_CONFIG_DATA block, not updated")
            continue
        path.write_text(new)
    print(f"[OK]    {uc} backend config: googleDemoUser = {vals['googleDemoUser']}")


if __name__ == "__main__":
    main()
