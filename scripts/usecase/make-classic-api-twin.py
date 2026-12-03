#!/usr/bin/env python3
"""Create the classic-gateway (APIM 4.7 Synapse) twin of a Platform-gateway API artefact.

    scripts/usecase/make-classic-api-twin.py use_cases/<id>/apim_artefacts/Platform<X>API [--forward-auth]

Writes use_cases/<id>/apim_artefacts/<X>API (an apictl project): same swagger, backend, paths and per-operation
x-auth-type, but name/context without "Platform", no gatewayType (= classic gateway, environment "Default"),
lifeCycleStatus PUBLISHED (shown in the APIM Dev Portal) and an API-level CORS config. --forward-auth adds
X-Forwarded-Authorization to the allowed CORS headers: the classic gateway strips Authorization before the
backend, so portals send the user token in that header too for backends that resolve the user from it
(refund/claims workflows). Overwrites an existing twin. Scopes are attached later by 02.1 (attach_api_scopes).
"""
import pathlib
import re
import shutil
import sys

args = [a for a in sys.argv[1:] if not a.startswith('--')]
forward_auth = '--forward-auth' in sys.argv
if len(args) != 1:
    sys.exit(__doc__)
src = pathlib.Path(args[0]).resolve()
if not src.name.startswith('Platform') or not (src / 'api.yaml').exists():
    sys.exit(f'Not a Platform* apictl project: {src}')
name = src.name[len('Platform'):]
dst = src.parent / name
if dst.exists():
    shutil.rmtree(dst)
shutil.copytree(src, dst)


def edit(path, fn):
    p = dst / path
    p.write_text(fn(p.read_text()))


def api_yaml(s):
    s = s.replace(f'name: {src.name}', f'name: {name}')
    s = re.sub(r'(\n  context: )/platform', r'\1/', s)
    s = re.sub(r'\n  gatewayVendor: [^\n]*', '', s)
    s = re.sub(r'\n  gatewayType: [^\n]*', '', s)
    s = re.sub(r'(\n  lifeCycleStatus: )\w+', r'\1PUBLISHED', s)
    # description: say what this twin is, keep the rest
    s = re.sub(r'(\n  description: \|\n)', r'\1    Classic-gateway (APIM 4.7, Dev Portal subscriptions) twin of '
               + src.name + ' - same backend and paths; created by scripts/usecase/make-classic-api-twin.py.\n', s, count=1)
    headers = ['authorization', 'Access-Control-Allow-Origin', 'Content-Type', 'SOAPAction', 'apikey']
    if forward_auth:
        headers.append('X-Forwarded-Authorization')
    cors = ('  corsConfiguration:\n    corsConfigurationEnabled: true\n    accessControlAllowOrigins:\n    - \'*\'\n'
            '    accessControlAllowCredentials: false\n    accessControlAllowHeaders:\n'
            + ''.join(f'    - {h}\n' for h in headers)
            + '    accessControlAllowMethods:\n' + ''.join(f'    - {m}\n' for m in
                                                       ['GET', 'PUT', 'POST', 'DELETE', 'PATCH', 'OPTIONS']))
    s = re.sub(r'\n  corsConfiguration:\n(    [^\n]*\n)+', '\n', s)
    s = s.replace('\n  endpointConfig:', '\n' + cors.rstrip('\n') + '\n  endpointConfig:', 1)
    return s


edit('api.yaml', api_yaml)
edit('api_meta.yaml', lambda s: s.replace(f'name: {src.name}', f'name: {name}'))
for sw in (dst / 'Definitions').glob('swagger.*'):
    sw.write_text(re.sub(r'(\n  title: )Platform ', r'\1', sw.read_text(), count=1))
(dst / 'deployment_environments.yaml').write_text(
    'type: deployment_environments\nversion: v4.6.0\ndata:\n -\n   displayOnDevportal: true\n   deploymentEnvironment: Default\n')
print(f'{dst}  (context /{re.search(r"context: /platform(\S+)", (src / "api.yaml").read_text()).group(1)})')
