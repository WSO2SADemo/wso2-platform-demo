#!/usr/bin/env python3
"""print-manual-steps.py [<usecase-id>] [--platform]

Prints, step by step, everything a PERSON still has to do after the automation (deploy-usecase.sh /
switch-usecase.sh, or a clean-cluster install) — the steps no script can do: /etc/hosts (sudo), trusting the
mkcert CA, first logins + TOTP enrolment, OBO consent pop-ups, the wallet (VC) flow on a phone, ICP human tasks,
Agent Manager registrations (SaaS console), the Devant MCP server + AMP Python agent, the Claude Code demo
session. Everything pack-specific (hosts, apps, users, roles, agents, wallet holders) is read from
use_cases/<id>/usecase.json + identity.json and credentials.json, with a live status where it can be checked
(✓ done / ✗ to do / · check yourself). No secrets are printed — passwords stay in site_passwords.json.

  <usecase-id>   default: credentials.json useCase.active
  --platform     also print the one-time platform steps of a clean-cluster install (accounts, keys, mkcert,
                 Google OAuth client, Platform Gateway token) — use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md

Called at the end of deploy-usecase.sh (so every switch prints it); skills industry-usecase and
insurance-clean-cluster-deployment tell Claude to show it after a deploy.
"""
import json, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
args = [a for a in sys.argv[1:] if not a.startswith("--")]
PLATFORM = "--platform" in sys.argv


def load(path, default=None):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


CRED = load(os.path.join(ROOT, "credentials.json"), {})
UC = args[0] if args else (CRED.get("useCase") or {}).get("active") or ""
if not UC:
    sys.exit("usage: print-manual-steps.py <usecase-id>  (no active use case in credentials.json)")
M = load(os.path.join(ROOT, "use_cases", UC, "usecase.json"))
if M is None:
    sys.exit(f"no manifest use_cases/{UC}/usecase.json")
IDN = load(os.path.join(ROOT, "use_cases", UC, "identity.json"), {})


def get(d, path, default=None):
    for k in path.split("."):
        if not isinstance(d, dict) or k not in d:
            return default
        d = d[k]
    return d


try:
    HOSTS_FILE = open("/etc/hosts").read()
except OSError:
    HOSTS_FILE = ""
IS_URL = get(CRED, "IdentityServer740.baseUrl", "https://<IS ngrok domain>")
BRAND = M.get("displayName") or UC
hosts = M.get("hosts", [])
n = [0]


def head(title):
    n[0] += 1
    print(f"\n{'─' * 100}\n{n[0]}. {title}\n{'─' * 100}")


def mark(ok):
    return "✓" if ok is True else ("✗" if ok is False else "·")


def line(text, ok=None, indent=3):
    print(f"{' ' * indent}{mark(ok)} {text}" if ok is not None else f"{' ' * indent}{text}")


def host_of(url):
    m = re.search(r"https?://([A-Za-z0-9.-]+)", url or "")
    return m.group(1) if m else ""


def app_hosts(app):
    cbs = get(app, "oidc.callbackURLs") or app.get("callbackURLs") or []
    out = []
    for cb in cbs:
        out += [h for h in re.findall(r"https://([A-Za-z0-9.\\-]+)", cb.replace("\\.", ".").replace("\\-", "-"))
                if h.replace(".", "").replace("-", "")]
    return [h for h in dict.fromkeys(out) if h in hosts]


def users_in(group):
    """identity.json: users = [{key, username, ...}], groups = [{name, members: [user keys]}]"""
    by_key = {u.get("key"): u.get("username") or u.get("key") for u in IDN.get("users") or [] if isinstance(u, dict)}
    users = []
    for g in IDN.get("groups") or []:
        if isinstance(g, dict) and g.get("name") == group:
            users += [by_key.get(m, m) for m in g.get("members", []) if isinstance(m, str)]
    return list(dict.fromkeys(users))


print("=" * 100)
print(f"  MANUAL STEPS — use case '{UC}' ({BRAND})   [✓ done  ✗ to do  · check yourself]")
print("  Everything else was done by the automation. Passwords: site_passwords.json (repo root, git-ignored).")
print("=" * 100)

# ─── 0. platform (clean cluster only) ─────────────────────────────────────────────────────────────
if PLATFORM:
    head("ONE-TIME PLATFORM SETUP (clean cluster only — details: use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md)")
    for key, what in [("openAI.wso2openAIKey", "OpenAI API key with credit (platform.openai.com → API keys; Billing must show a balance)"),
                      ("pinecone.APIKey", "Pinecone API key + a 1536-dim index (pinecone.url)"),
                      ("ngrok.authtoken", "ngrok account: reserved domain + authtoken (IS is published on it)"),
                      ("AIMoesif.key", "Moesif keys (AIMoesif / APIPlatformMoesif / APIMAIOMoesif .key)"),
                      ("google.clientId", "Google OAuth client — redirect URI " + IS_URL + "/commonauth (google.clientId/clientSecret)"),
                      ("platformGateway.registrationToken", "Platform Gateway registration token — APIM Admin Portal → Gateways")]:
        line(f"{what}   [credentials.json {key}]", bool(get(CRED, key)))
    line("Trust the demo CA once:  mkcert -install   (asks for your Mac password), then chrome://restart", None)
    line("Keep the Mac awake during workflow demos (sleep freezes the workflow timers):  caffeinate -d", None)

# ─── 1. hosts ─────────────────────────────────────────────────────────────────────────────────────
head("/etc/hosts — needs sudo, only you can do it")
missing = [h for h in hosts if not re.search(rf"(^|\s){re.escape(h)}(\s|$)", HOSTS_FILE, re.M)]
line("Add this line (sudo nano /etc/hosts), or print all lines: scripts/usecase/print-hosts.sh " + UC, not missing)
print(f"\n   127.0.0.1\t{' '.join(hosts)}\n")
if missing:
    line("missing now: " + ", ".join(missing), False)
line("Browser shows a certificate warning? Run once: mkcert -install, then chrome://restart", None)

# ─── 2. logins + TOTP ─────────────────────────────────────────────────────────────────────────────
head("First logins and TOTP enrolment (one time per user; a recreated user enrols again)")
line("Users and passwords per site: site_passwords.json → useCaseSites (regenerate: scripts/usecase/generate-site-passwords.py)")
for app in IDN.get("applications") or []:
    steps = app.get("authSteps") or []
    if not any("LOCAL/totp" in s for s in steps):
        continue
    first = steps[0] if steps else []
    opts = ["username + password"] + (["Google"] if "$google" in first else []) + (["Personal Wallet"] if "$wallet" in first else [])
    hs = app_hosts(app)
    line(f"{app.get('name')}  ({', '.join('https://' + h for h in hs) or 'see identity.json'})")
    line(f"login options: {', '.join(opts)}; then TOTP", indent=6)
    if "$wallet" in first:
        line("wallet logins SKIP TOTP (adaptive script wallet-skips-totp.js); Google and password logins do not", indent=6)
print("""
   How to enrol TOTP (first login of each user):
     a) Open the portal → Log in → username + password (or Google).
     b) IS shows "Enable TOTP" with a QR code → scan it with Google Authenticator / Microsoft Authenticator / 1Password.
     c) Type the 6-digit code → you land in the portal. Next logins only ask for the code.
     d) A user that was deleted and recreated (teardown/switch) enrols again on its next login.""")

# ─── 3. OBO consent ───────────────────────────────────────────────────────────────────────────────
head("Agent consent (OBO) — the first agent action of each user opens a consent pop-up")
line("Allow pop-ups for the portal hosts in the browser (the consent page opens in a pop-up).")
line(f"Customer portal → assistant chat → ask it to do something (buy an item, start a return) → 'Authorize' link →")
line("sign in again if asked → Allow → the pop-up closes → send the request again (the agent now acts as you).", indent=6)
line("Employee portal → assistant chat → a status change needs the MANAGER's consent: log in as the manager user,", None)
line("an employee's consent grants no update scope and the agent refuses (that is the demo).", indent=6)
line("Consent lasts for the chat session; a new session (page reload) asks again.")

# ─── 4. wallet / VC ───────────────────────────────────────────────────────────────────────────────
vc = M.get("vc") or {}
if vc:
    holders = [(h.get("username") or h.get("email") or "?") if isinstance(h, dict) else str(h) for h in vc.get("holders", [])]
    hg = vc.get("holderGroupRole") or {}
    head("Wallet (verifiable credential) login — on a phone")
    print(f"""   One time per phone:
     a) Install "Heidi Wallet" (App Store / Play Store).
     b) Heidi → Settings → Connections → Untrusted Issuer/Verifier → "Always Ask" (the demo issuer is not on a trust list).
   Get the credential (once per holder; repeat after an IS hostname change):
     c) Browser → https://gov-id.demo.choreolabs.com (National Digital ID Agency) → log in as a holder:
        {', '.join(holders) or '(see usecase.json vc.holders)'}   (password: site_passwords.json → gov-id portal)
     d) "Add to wallet" shows a QR → scan it with Heidi → sign in again inside Heidi (gov) → the "Person Identity" card is added.
   Log in with it:
     e) {BRAND} customer portal → "Sign in with Personal Wallet" → scan the QR with Heidi → check the card name → Share.
        No TOTP after a wallet login.
     f) First wallet login of a holder WITHOUT an account creates one (JIT) that has NO role yet — activate it:
        IS Console {IS_URL}/console (admin) → User Management → Groups → "{hg.get('group', 'citizen')}" → Add user
        (the group carries {hg.get('role', 'the customer role')}). Then log in again.
   Verifier demo (no login):
     g) https://vc-verifier.demo.choreolabs.com → Verify → scan with Heidi → Share → result page shows VERIFIED + the claims.
   Before a demo run: delete test JIT users you created (IS Console → Users), keep the card in Heidi.""")

# ─── 5. ICP human tasks ───────────────────────────────────────────────────────────────────────────
ac = get(M, "icp.accessControl") or []
if ac:
    head("Durable workflow — human tasks in the ICP task inbox")
    print("   a) https://icp.demo.choreolabs.com → 'Sign in with SSO' (NOT admin/admin: the admin sees no tasks) →")
    print("      log in with the IS user (+ TOTP if asked).")
    for i, r in enumerate(ac):
        users = users_in(r.get("ssoGroup", ""))
        print(f"   b{i + 1}) {r.get('role')}: members of IS group {r.get('ssoGroup')}"
              + (f" — e.g. {', '.join(users)}" if users else "") + f"  (ICP group '{r.get('group')}')")
    print("   c) ICP → Human Tasks → open the task → read the request (and the uploaded document) → complete it.")
    print("      Order for a request above the auto-approve limit: the first role reviews, the second releases.")
    print("   d) Role mappings apply on the user's NEXT SSO login — log out of ICP and in again after a fresh deploy.")
    print("   e) Keep the Mac awake while a request waits (caffeinate -d) — sleep freezes the workflow timers.")

# ─── 6. Agent Manager tracing for the k8s agents ──────────────────────────────────────────────────
agents = get(M, "agentManager.agents") or []
if agents:
    head("Agent Manager (SaaS) — traces of the k8s Ballerina agents (manual by design)")
    def am_have(k):
        return bool(get(CRED, f"agentManagerCredentials.{k}.AMP_OTEL_ENDPOINT")) and bool(get(CRED, f"agentManagerCredentials.{k}.AMP_AGENT_API_KEY"))
    for a in agents:
        generic = a.split("_", 1)[1] if a.count("_") >= 2 else a   # retail_customer_agent -> customer_agent
        if am_have(a):
            line(f"credentials.json agentManagerCredentials.{a} (pack-specific)", True)
        else:
            line(f"credentials.json agentManagerCredentials.{generic} (shared by every pack) or .{a}", am_have(generic))
    print(f"""   a) Agent Manager console → Projects → <project> → + Add Agent → "Externally-Hosted Agent", named exactly as above
      (or reuse an existing registration — then copy its values; check the key's JWT 'sub').
   b) Generate the API key and copy the OTel endpoint + key IMMEDIATELY (shown once).
   c) Paste them into credentials.json under agentManagerCredentials.<role>_agent (customer_agent / internal_agent /
      guardrail_agent: reused by every pack) or <pack>_<role>_agent to override for one pack, and tell Claude "updated" —
      Claude redeploys:
        scripts/usecase/deploy-usecase.sh {UC} --only customer-agent --reuse-images   (same for internal-agent, guardrail-agent)
   d) Tracing is OFF by default (small SaaS span quota). For a demo:  scripts/usecase/agent-tracing.sh on   (after: off)""")
    line(f"tracing now: {'ON' if get(CRED, 'AgentManager.tracingEnabled') else 'OFF'} (traced agents: {get(CRED, 'AgentManager.tracedAgents', ['*_customer_agent'])})")

# ─── 7. Devant MCP + AMP Python agent ─────────────────────────────────────────────────────────────
head(f"Agent Manager Cloud Python agent + MCP server on Devant (runbook: GitHub ramindu90/amp-python-agents, folder {UC}/README.md)")
print(f"""   A. Devant → your project → + Create → Integration → GitHub ramindu90/iPaaSMocks, branch main, project path {UC}mcp,
      type "MCP Service" → wait for build + deploy → Settings: turn OFF scale-to-zero (cold start → 504) →
      Promote to Production → copy the Production URL ending in /mcp. Check: curl tools/list on it.
   B. Agent Manager → Organization → Resources → LLM Service Providers → reuse the OpenAI one or add "{UC}-openai"
      (template OpenAI, your OpenAI key) → Access Control: allow gpt-4o-mini.
   C. Resources → MCP Servers → Register: name "{UC}-mcp", context "/{UC}", endpoint = the Devant URL →
      (secured Devant endpoint: Advanced → header api-key) → Fetch Server Info → Add → Create.
   D. Projects → + Add Agent → Platform-Hosted → Source Code: repo https://github.com/ramindu90/amp-python-agents,
      branch main, Project Path "{UC}", Python 3.12, start command "python main.py", Chat Agent, auto-instrumentation on,
      LLM = step B, MCP proxy = step C → Deploy.
   E. Attached the LLM/MCP later? Configure → LLM / Tool Configurations → Save → Redeploy.
   F. Try It: the test prompts in the folder README (Part F).
   Gotcha: a Prompt Decorator with "Text" needs Json Path $.messages[-1].content (or empty).""")

# ─── 8. Claude Code demo session ──────────────────────────────────────────────────────────────────
ck = get(M, "claudeCode.keyPath")
head("Claude Code demo session (the use case's Claude Code proxy got a new key)")
line(f"Proxy key minted into credentials.json {ck or 'claude.codeProxy.<id>.apiKey'}", bool(get(CRED, ck)) if ck else None)
line(f"Settings file updated: credentials.json claude.codeDemoSettingsFile → {get(CRED, 'claude.codeDemoSettingsFile', '(not set)')}")
line("Restart that Claude Code demo session (quit and start again) so it picks up the new key and URL.")
if get(M, "githubMcp"):
    line("GitHub MCP (deploy step github-mcp-proxy): .mcp.json server github-via-wso2-gateway, claude.ai connectors hidden")
    line("GitHub PAT in credentials.json github.mcpPat (fine-grained, read-only, demo repos only)", bool(get(CRED, "github.mcpPat")))
    line("is740 client app ClaudeCodeGitHubMcp → credentials.json github.mcpClient", bool(get(CRED, "github.mcpClient.clientId")))
    line(f"Start claude from the demo project folder → /mcp shows only github-via-wso2-gateway. Allowlist: {get(M, 'githubMcp.definition')} "
         f"(edit + re-run scripts/usecase/github-mcp-proxy.sh {UC}). Steps: use_cases/retail/README.md")

# ─── 9. optional ──────────────────────────────────────────────────────────────────────────────────
head("Optional / on request")
line(f"Curity login on the employee portal: features/curity/portal-login/enable.sh {UC} + "
     f"scripts/usecase/deploy-usecase.sh {UC} --only ui-apps (Curity licence expires — check)")
line("Agent Manager evaluators for the agents: set up in the Agent Manager console (Evaluations).")
line(f"Login page hero image: use_cases/{UC}/branding/login-hero.webp (≤ 28 KB) — change it with skill usecase-image-prompt.")

print(f"\n{'=' * 100}\n  Checks after the manual steps: scripts/usecase/status-usecase.sh {UC} · "
      f"use_cases/{UC}/scripts/ai-gw-smoke-test.sh (wait ~75 s between runs)\n{'=' * 100}")
