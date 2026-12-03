#!/usr/bin/env python3
"""render-local-config.py <usecase-id> [--force] [--list]

Creates a use-case pack's gitignored local config files from their tracked templates (*.tmpl) and credentials.json:

  use_cases/<id>/integration/<pkg>/Config.toml.tmpl                  -> Config.toml
  use_cases/<id>/integration/<pkg>/config-map-<pkg>.yaml.tmpl         -> config-map-<pkg>.yaml
  use_cases/<id>/integration/<pkg>/ballerina-<name>-secrets.yaml.tmpl -> ballerina-<name>-secrets.yaml
  use_cases/<id>/mock_<id>_backend/...                                (same)

The real files hold secrets, so they stay gitignored; a fresh clone has only the templates. Placeholders:
  {{cred:a.b.c}}     the credentials.json value at a.b.c
  {{b64cred:a.b.c}}  the same, base64-encoded (Kubernetes Secret data)
  {{repo}}           the repo root (absolute keystore paths for a local `bal run`)
A value that credentials.json doesn't have yet (empty, or still the example's your-.../<...> placeholder) renders
as "" — the pack's deploy scripts fill those later (LLM proxy keys, IS app/agent ids, ICP bridge block via
configure-icp-integration.sh, Agent Manager tracing via agent-tracing.sh).

Never overwrites an existing file (the deploy scripts keep those up to date) unless --force. --list only shows
what would be created. Run by every pack script that reads these files, so you normally don't call it by hand.
"""
import base64, glob, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
args = [a for a in sys.argv[1:] if not a.startswith('--')]
if len(args) != 1:
    sys.exit(__doc__)
UC = args[0]
FORCE, LIST, QUIET = '--force' in sys.argv, '--list' in sys.argv, '--quiet' in sys.argv
UC_DIR = os.path.join(ROOT, 'use_cases', UC)
if not os.path.isdir(UC_DIR):
    sys.exit(f'[ERROR] no use case {UC_DIR}')
CRED_FILE = os.path.join(ROOT, 'credentials.json')
CRED = json.load(open(CRED_FILE)) if os.path.exists(CRED_FILE) else {}

def cred(path):
    node = CRED
    for k in path.split('.'):
        node = node.get(k) if isinstance(node, dict) else None
    if not isinstance(node, str) or node.startswith(('your-', '<')):
        return None
    return node

PH = re.compile(r'\{\{(cred|b64cred):([A-Za-z0-9_.\-]+)\}\}|\{\{repo\}\}')

templates = sorted(t for t in glob.glob(os.path.join(UC_DIR, '**', '*.tmpl'), recursive=True)
                   if '/node_modules/' not in t and '/target/' not in t)
made = kept = 0
for tmpl in templates:
    out = tmpl[:-len('.tmpl')]
    rel = os.path.relpath(out, ROOT)
    if os.path.exists(out) and not FORCE:
        kept += 1
        continue
    missing = []
    def sub(m):
        if m.group(0) == '{{repo}}':
            return ROOT
        val = cred(m.group(2))
        if val is None:
            missing.append(m.group(2)); val = ''
        return base64.b64encode(val.encode()).decode() if m.group(1) == 'b64cred' else val
    text = PH.sub(sub, open(tmpl).read())
    if LIST:
        print(f'[would create] {rel}' + (f'  (empty for now: {", ".join(sorted(set(missing)))})' if missing else ''))
        continue
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w') as f:
        f.write(text)
    made += 1
    print(f'[OK]    created {rel}')
    if missing and not QUIET:
        print(f'        empty until a deploy script fills them: {", ".join(sorted(set(missing)))}')
if not LIST and (made or not QUIET):
    print(f'[INFO]  {UC}: {made} local config file(s) created from templates, {kept} already present')
