#!/usr/bin/env python3
"""Create the Platform-gateway twin of a classic-gateway API artefact (reverse of make-classic-api-twin.py).

    scripts/usecase/make-platform-api-twin.py use_cases/<id>/apim_artefacts/<X>API

Writes use_cases/<id>/apim_artefacts/Platform<X>API (an apictl project): same swagger, backend, paths and
per-operation x-auth-type, name/context prefixed with "Platform", gatewayType APIPlatform, lifeCycleStatus CREATED
(Platform APIs are listed in the API Portal, not the APIM Dev Portal) and no API-level CORS: the pack's 02.3 attaches
the cors + jwt-auth policies per operation and deploys it to platform-gw (add a deploy_platform_api call there).
Overwrites an existing twin.
"""
import pathlib
import re
import shutil
import sys

args = [a for a in sys.argv[1:] if not a.startswith('--')]
if len(args) != 1:
    sys.exit(__doc__)
src = pathlib.Path(args[0]).resolve()
if src.name.startswith('Platform') or not (src / 'api.yaml').exists():
    sys.exit(f'Not a classic apictl project: {src}')
name = 'Platform' + src.name
dst = src.parent / name
if dst.exists():
    shutil.rmtree(dst)
shutil.copytree(src, dst)


def edit(path, fn):
    p = dst / path
    p.write_text(fn(p.read_text()))


def api_yaml(s):
    s = s.replace(f'name: {src.name}', f'name: {name}')
    s = re.sub(r'(\n  context: )/', r'\1/platform', s, count=1)
    s = re.sub(r'(\n  lifeCycleStatus: )\w+', r'\1CREATED', s)
    s = re.sub(r'\n  isDefaultVersion: [^\n]*', '', s)
    s = re.sub(r'\n  gateway(Vendor|Type): [^\n]*', '', s)
    s = re.sub(r'(\n  lifeCycleStatus: CREATED)', r'\1\n  gatewayVendor: wso2\n  gatewayType: APIPlatform', s, count=1)
    s = re.sub(r'\n  corsConfiguration:\n(    [^\n]*\n)+', '\n', s)
    s = re.sub(r'(\n  description: \|\n)', r'\1    Platform Gateway twin of ' + src.name
               + ' - same backend and paths; created by scripts/usecase/make-platform-api-twin.py.\n', s, count=1)
    return s


edit('api.yaml', api_yaml)
edit('api_meta.yaml', lambda s: s.replace(f'name: {src.name}', f'name: {name}'))
for sw in (dst / 'Definitions').glob('swagger.*'):
    sw.write_text(re.sub(r'(\n  title: )', r'\1Platform ', sw.read_text(), count=1))
print(f'{dst}  (context /platform{re.search(r"context: /(\S+)", (src / "api.yaml").read_text()).group(1)})')
