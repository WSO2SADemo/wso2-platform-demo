#!/usr/bin/env python3
"""Check scenarios/*.json (the single source), then copy them into both agents and write the per-pack runbooks.

- check: every industry pack (use_cases/<id>/ with usecase.json + identity.json) has scenarios/<id>.json; both
  tool allowlists exist on the pack's MCP server (~/WSO2Integrator/ipaas/<mcpServer.devantFolder>/mcp_server.bal,
  skipped with a warning if that clone is missing); the OAuth scopes cover every MCP tool exactly once; each role
  holds the scopes its agent's tools need; the revoke demo targets a specialist tool.
- concierge-agent/scenarios.bal : SCENARIOS map (id -> JSON text), compiled in, because a platform-hosted
  Ballerina agent has no reliable way to read files next to its source.
- specialist-agent/scenarios/*.json : read at runtime by the Python A2A agent.
- runbooks/<id>.md : the Choreo Agent Manager console runbook for that pack (generated, do not edit).

Usage: scripts/gen-scenarios.py            check + generate (run after editing any scenario file, commit the output)
       scripts/gen-scenarios.py --check    check only (exit 1 on a problem); new-usecase.py and the playbook use it
"""
import json
import os
import pathlib
import re
import shutil
import sys

root = pathlib.Path(__file__).resolve().parent.parent
repo = root.parent.parent.parent
ipaas = pathlib.Path(os.environ.get("IPAAS_DIR", pathlib.Path.home() / "WSO2Integrator/ipaas"))
src = sorted((root / "scenarios").glob("*.json"))
problems: list[str] = []
warnings: list[str] = []


def mcp_tools(folder: str) -> list[str] | None:
    f = ipaas / folder / "mcp_server.bal"
    if not f.exists():
        return None
    return re.findall(r"remote function (\w+)\s*\(", f.read_text())


def check(d: dict, name: str) -> None:
    def bad(msg):
        problems.append(f"{name}: {msg}")

    for key in ("id", "brand", "industry", "mcpServer", "concierge", "specialist", "demo", "oauth"):
        if key not in d:
            bad(f"missing '{key}'")
    if problems and problems[-1].startswith(f"{name}: missing"):
        return
    if d.get("draft"):
        warnings.append(f"{name}: still a draft ({d['draft']})")
    if d["id"] != pathlib.Path(name).stem:
        bad(f"id '{d['id']}' does not match the file name")
    ctools, stools = d["concierge"].get("tools", []), d["specialist"].get("tools", [])
    if not ctools or not stools:
        bad("concierge.tools and specialist.tools must both be non-empty")
    if not d["demo"].get("prompts"):
        bad("demo.prompts is empty")
    if len(d["demo"].get("expect", [])) != len(d["demo"].get("prompts", [])):
        bad("demo.expect needs one line per demo.prompts entry")
    oauth = d["oauth"]
    scopes: dict = oauth.get("scopes", {})
    scope_of: dict[str, str] = {}
    for scope, tools in scopes.items():
        for t in tools:
            if t in scope_of:
                bad(f"tool {t} is in scopes {scope_of[t]} and {scope}")
            scope_of[t] = scope
    tools = mcp_tools(d["mcpServer"]["devantFolder"])
    if tools is None:
        warnings.append(f"{name}: {ipaas / d['mcpServer']['devantFolder']} not found, tool names not checked")
    else:
        for t in ctools + stools:
            if t not in tools:
                bad(f"allowlisted tool {t} is not on {d['mcpServer']['devantFolder']} ({', '.join(tools)})")
        for t in tools:
            if t not in scope_of:
                bad(f"MCP tool {t} has no scope (a tool without a scope is open to every agent)")
        for t in scope_of:
            if t not in tools:
                bad(f"scope {scope_of[t]} names {t}, which {d['mcpServer']['devantFolder']} does not have")
    for agent, role_key in (("concierge", "conciergeRole"), ("specialist", "specialistRole")):
        role = oauth.get(role_key) or {}
        if not role.get("name") or not role.get("scopes"):
            bad(f"oauth.{role_key} needs name and scopes")
            continue
        for s in role["scopes"]:
            if s not in scopes:
                bad(f"oauth.{role_key} uses unknown scope {s}")
        for t in d[agent]["tools"]:
            if scope_of.get(t) not in role["scopes"]:
                bad(f"{agent} tool {t} needs scope {scope_of.get(t)}, which {role['name']} lacks")
    rv = oauth.get("revokeDemo") or {}
    if rv.get("tool") not in stools:
        bad("oauth.revokeDemo.tool must be one of the specialist's tools")
    if rv.get("scope") in scopes:
        bad("oauth.revokeDemo.scope must be a NEW scope (not one the roles already hold)")


data = {}
for f in src:
    d = json.loads(f.read_text())
    data[f.stem] = d
    check(d, f.name)
packs = sorted(p.parent.name for p in (repo / "use_cases").glob("*/usecase.json") if (p.parent / "identity.json").exists())
for pack in packs:
    if pack not in data:
        problems.append(f"use_cases/{pack} has no scenarios/{pack}.json: every industry pack needs the A2A scenario "
                        f"(copy the closest scenario file, see README 'New pack')")

for w in warnings:
    print(f"[WARN] {w}")
if problems:
    for p in problems:
        print(f"[FAIL] {p}")
    sys.exit(1)
print(f"[OK]   {len(data)} scenarios checked, packs covered: {', '.join(packs)}")
if "--check" in sys.argv:
    sys.exit(0)

# ---------------------------------------------------------------- agents
entries = []
for d in data.values():
    text = json.dumps(d, ensure_ascii=False, separators=(",", ":"))
    if "`" in text or "${" in text:
        raise SystemExit(f"{d['id']}: backtick or ${{ not allowed in scenario text")
    entries.append(f'    "{d["id"]}": string `{text}`')
bal = (
    "// GENERATED by scripts/gen-scenarios.py from ../scenarios/*.json. Do not edit.\n"
    "final readonly & map<string> SCENARIOS = {\n" + ",\n".join(entries) + "\n};\n"
)
(root / "concierge-agent" / "scenarios.bal").write_text(bal)
dst = root / "specialist-agent" / "scenarios"
dst.mkdir(exist_ok=True)
for old in dst.glob("*.json"):
    old.unlink()
for f in src:
    shutil.copy(f, dst / f.name)


# ---------------------------------------------------------------- runbooks
def code(xs):
    return ", ".join(f"`{x}`" for x in xs)


def runbook(d: dict) -> str:
    c, s, o, m, demo = d["concierge"], d["specialist"], d["oauth"], d["mcpServer"], d["demo"]
    pid = d["id"]
    llm = f"{pid}-openai"
    cr, sr, rv = o["conciergeRole"], o["specialistRole"], o["revokeDemo"]
    group = o.get("group", "customer-facing-agents")
    scope_rows = "\n".join(
        f"| `{sc}` | {code(tools)} | {'yes' if sc in cr['scopes'] else ''} | {'yes' if sc in sr['scopes'] else ''} |"
        for sc, tools in o["scopes"].items())
    tests = "\n".join(f"{i}. \"{p}\"  \n   → {e}" for i, (p, e) in enumerate(zip(demo["prompts"], demo["expect"]), 1))
    backup = "\n".join(f"- \"{b}\"" for b in demo.get("backup", [])) or "- (none)"
    backend = (f" `{m['devantFolder']}` calls the pack's REST service `{m['backendFolder']}`, so deploy and promote "
               f"that one on Devant too (Part A of the pack README covers both)." if m.get("backendFolder") else "")
    return f"""<!-- GENERATED by scripts/gen-scenarios.py from scenarios/{pid}.json. Do not edit; change the scenario and re-run. -->
# {d['brand']}: A2A agent pair on Choreo Agent Manager (`SCENARIO={pid}`)

Two platform-hosted agents in the Choreo Agent Manager project `{pid}`:

| | Concierge (Chat Agent) | Specialist (A2A Agent) |
|---|---|---|
| Name | `{c['name']}` ({c['displayName']}) | `{s['name']}` ({s['displayName']}) |
| Built with | WSO2 Integrator (Ballerina 2201.13.4) | Python 3.12, official `a2a-sdk`, LangGraph |
| MCP tools (allowlist) | {code(c['tools'])} | {code(s['tools'])} |
| Role on `{m['ampName']}` | `{cr['name']}` (through the group `{group}`) | `{sr['name']}` (assigned directly) |

The concierge answers from its own tools and hands the money case to the specialist over A2A 1.0
(skill **{s['skill']['name']}**): {s['description']}

## 0. Prerequisites (the pack's Python agent runbook, `amp-python-agents/{pid}/README.md`)

- Part A: MCP server `{m['devantFolder']}` on Devant, scale-to-zero off, promoted to Production, URL ending in `/mcp`.{backend}
- Part B: LLM Service Provider `{llm}` (OpenAI, current key), `gpt-4o-mini` allowed under **Access Control**, and its
  **Prompt Decorator** set to Json Path `$.messages` → **`messages`** → **Add item**, Role `system`, Content = the ChoreoLabs
  background (exact text in Part B step 4). Not **Text** with `$.messages[-1].content`: the Python specialist then fails every
  LLM call with 500 "use promptDecoratorConfig.messages when jsonPath resolves to an array".
- Part C: MCP server `{m['ampName']}` registered with the Devant URL.

## 1. MCP server on OAuth (AgentID), with one scope per tool

**Resources → MCP Proxies → `{m['ampName']}` → Environment → Security**: method **OAuth**. Under **Authorization → Scopes**
create the scopes, then under **Tools** give each tool its scope. A tool without a scope is open to every authenticated
agent, so every tool gets one; `back_office` is for the tools neither agent may call.

| Scope | Tools | `{cr['name']}` | `{sr['name']}` |
|---|---|---|---|
{scope_rows}

## 2. Specialist: A2A Agent (Python), deploy first

Project `{pid}` → **Add Agent** → **Platform-Hosted Agent** → **Source Code**:

| Field | Value |
|---|---|
| Name | `{s['name']}` |
| Repository / Branch | `https://github.com/ramindu90/amp-python-agents` / `main` |
| Project Path | `a2a/specialist-agent` |
| Build | Python `3.12`, start command `python main.py` |
| Enable auto instrumentation | on |
| Agent Type | **A2A Agent**, port **9099** |
| Env vars | `SCENARIO={pid}`, `MCP_AUTH=oauth` |
| LLM provider / MCP | `{llm}` / `{m['ampName']}` |

When it's deployed:
- **Security** (left nav) → **API Keys** → pick the environment → **Create**. Copy the key: it is the concierge's
  `SPECIALIST_A2A_API_KEY`. If the page says API key security is off, turn on **API Key Security** under
  **Configure → A2A** first.
- **Configure → A2A**: the agent card shows the skill **{s['skill']['name']}** (**Refetch** if it says Failed).
- Copy the **Invoke URL**.

## 3. Concierge: Chat Agent (WSO2 Integrator)

**Add Agent** → **Platform-Hosted Agent** → **Source Code**:

| Field | Value |
|---|---|
| Name | `{c['name']}` |
| Repository / Branch | `https://github.com/ramindu90/amp-python-agents` / `main` |
| Project Path | `a2a/concierge-agent` |
| Build | Ballerina (version from `Ballerina.toml`) |
| Enable auto instrumentation | on |
| Agent Type | **Chat Agent**, port 8000, `/chat` |
| Env vars | `SCENARIO={pid}`, `MCP_AUTH=oauth`, `SPECIALIST_A2A_URL=<specialist invoke URL>`, `SPECIALIST_A2A_API_KEY=<specialist key>` (**secret**) |
| LLM provider / MCP | `{llm}` / `{m['ampName']}` |

## 4. Roles and groups (before the first chat)

An agent without a role gets no tools under OAuth. **Roles and Groups** (per environment):

1. Role `{sr['name']}`: scopes {code(sr['scopes'])}; assign it to `{s['name']}` directly.
2. Role `{cr['name']}`: scopes {code(cr['scopes'])}.
3. Group `{group}`: add the role `{cr['name']}`, then add the agent `{c['name']}` to the group.

Tokens are cached up to an hour: after changing an agent's roles once it has chatted, redeploy that agent. Logs show
`Minted AgentID access token … scopes=…` and `MCP tools ready … auth="oauth"`.

## 5. Test (Try It on `{c['name']}`)

{tests}

From a terminal: `CHAT_URL=<concierge invoke url> CHAT_KEY=<key> A2A_URL=<specialist invoke url> A2A_KEY=<key> ./test.sh {pid}`
(in `features/agent-manager/integrator-a2a`).

Backup prompts (when the demo data is used up):
{backup}

Reset: {demo.get('reset', 'restart the MCP server on Devant.')}

## 6. Traces and evaluation

- Concierge trace: agent span with the LLM spans, the MCP tool spans and `askSpecialist` (the HTTP call to the specialist's `/rpc`).
- Specialist trace (same hand-off, separate trace): `invoke_agent {s['name']}` → `chat gpt-4o-mini` → `execute_tool …`.
- **Evaluation → Add Monitor** on both agents ("Past Traces" for a time window, or "Future Traces" every ≥ 5 min); scores
  show on the dashboard, in the trace list's Score column and in a span's Scores tab.

## 7. Governance moves for the demo

| Move | How | What the audience sees |
|---|---|---|
| Least privilege | Show the scope table above and the roles | Each agent calls only its own tools with its own AgentID token |
| Revoke a tool live | On `{m['ampName']}`, add a new scope `{rv['scope']}` to `{rv['tool']}` (in addition to its current one) | The next hand-off fails with a permissions error; the concierge keeps answering everything else. Remove the scope to restore |
| Kill switch | **Suspend** `{s['name']}` (Deploy page) | The concierge says the desk is temporarily unavailable; its own tools still work. Resume to restore |
| Revoke the caller | Delete the specialist's API key the concierge uses | Same as suspend, but only for that caller |
| Guardrail | Add a guardrail to the concierge's LLM configuration | Applied without a redeploy |

Troubleshooting: `features/agent-manager/integrator-a2a/README.md` (also `amp-python-agents/a2a/README.md`).
"""


rb = root / "runbooks"
rb.mkdir(exist_ok=True)
for d in data.values():
    (rb / f"{d['id']}.md").write_text(runbook(d))
print(f"[OK]   {len(data)} scenarios -> concierge-agent/scenarios.bal, specialist-agent/scenarios/, runbooks/: "
      + ", ".join(data))
