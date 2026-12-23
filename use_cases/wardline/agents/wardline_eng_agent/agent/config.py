"""Settings: everything Agent Manager hands an externally hosted agent, read from config.env (see
config.example.env). An environment variable of the same name wins over the file.

Run as a script, it checks the file and prints the few values start.sh needs:
    python3 agent/config.py config.env
Standard library only at import time, so start.sh can run it before the virtualenv exists.
"""

from __future__ import annotations

import os
import ssl
import sys
from dataclasses import dataclass
from functools import cached_property
from pathlib import Path

REQUIRED = ["LLM_URL", "LLM_API_KEY", "MCP_URL", "AGENTID_CLIENT_ID", "AGENTID_CLIENT_SECRET",
            "AGENTID_TOKEN_ENDPOINT", "AGENTID_SCOPES"]


def read_env_file(path: str | Path) -> dict[str, str]:
    """KEY=VALUE lines. A value may be quoted ("..." or '...'); an unquoted value ends at ' #' (a comment).
    Nothing is expanded, so secrets with $ or backslashes are taken as they are."""
    out: dict[str, str] = {}
    for raw in Path(path).read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key, value = key.strip().removeprefix("export ").strip(), value.strip()
        if value[:1] in ('"', "'"):
            quote, i, buf = value[0], 1, []
            while i < len(value) and value[i] != quote:
                if quote == '"' and value[i] == "\\" and i + 1 < len(value):
                    i += 1
                buf.append(value[i])
                i += 1
            value = "".join(buf)
        else:
            value = value.split(" #", 1)[0].split("\t#", 1)[0].strip()
        out[key] = value
    return out


@dataclass(frozen=True)
class Config:
    # LLM: the agent's LLM configuration in Agent Manager (its proxy on the gateway; key sent as API-Key)
    llm_url: str
    llm_api_key: str
    model: str
    # MCP: the agent's MCP configuration (an MCP server on the Agent Manager gateway, Agent ID security)
    mcp_url: str
    # Agent ID: the agent's OAuth client in the environment's identity provider
    agentid_client_id: str
    agentid_client_secret: str
    agentid_token_endpoint: str
    agentid_scopes: str
    # Tracing (optional)
    otel_endpoint: str
    otel_api_key: str
    ca_file: str
    # Behaviour
    agent_name: str
    agent_id: str
    system_prompt: str
    github_owner: str
    github_repo: str
    sample_questions: list[str]
    agent_port: int
    ui_port: int

    @classmethod
    def load(cls, path: str | Path | None = None) -> "Config":
        path = Path(path or os.environ.get("AGENT_CONFIG", Path(__file__).resolve().parent.parent / "config.env"))
        values = read_env_file(path) if path.exists() else {}
        base = path.parent

        def get(name: str, default: str = "") -> str:
            return (os.environ.get(name) or values.get(name) or default).strip()

        ca = get("CA_FILE")
        if ca and not os.path.isabs(ca):
            ca = str((base / ca).resolve())
        return cls(
            llm_url=get("LLM_URL").rstrip("/"),
            llm_api_key=get("LLM_API_KEY"),
            model=get("LLM_MODEL", "gpt-4o-mini"),
            mcp_url=get("MCP_URL"),
            agentid_client_id=get("AGENTID_CLIENT_ID"),
            agentid_client_secret=get("AGENTID_CLIENT_SECRET"),
            agentid_token_endpoint=get("AGENTID_TOKEN_ENDPOINT"),
            agentid_scopes=get("AGENTID_SCOPES"),
            otel_endpoint=get("OTEL_ENDPOINT"),
            otel_api_key=get("OTEL_API_KEY"),
            ca_file=ca,
            agent_name=get("AGENT_NAME", "Agent Manager sample agent"),
            agent_id=get("AGENT_ID", "sample-agent"),
            system_prompt=get("SYSTEM_PROMPT"),
            github_owner=get("GITHUB_OWNER"),
            github_repo=get("GITHUB_REPO"),
            sample_questions=[q.strip() for q in get("SAMPLE_QUESTIONS").split("|") if q.strip()],
            agent_port=int(get("AGENT_PORT", "8000")),
            ui_port=int(get("UI_PORT", "3000")),
        )

    def missing(self) -> list[str]:
        have = {"LLM_URL": self.llm_url, "LLM_API_KEY": self.llm_api_key, "MCP_URL": self.mcp_url,
                "AGENTID_CLIENT_ID": self.agentid_client_id, "AGENTID_CLIENT_SECRET": self.agentid_client_secret,
                "AGENTID_TOKEN_ENDPOINT": self.agentid_token_endpoint, "AGENTID_SCOPES": self.agentid_scopes}
        return [n for n in REQUIRED if not have[n]]

    @cached_property
    def ssl_context(self) -> ssl.SSLContext:
        """Public CAs plus CA_FILE (the k8demo gateway and identity provider use certificates from its root CA)."""
        import certifi

        ctx = ssl.create_default_context(cafile=certifi.where())
        if self.ca_file and os.path.exists(self.ca_file):
            ctx.load_verify_locations(self.ca_file)
        return ctx


if __name__ == "__main__":  # used by start.sh
    from shlex import quote
    from urllib.parse import urlparse

    cfg = Config.load(sys.argv[1] if len(sys.argv) > 1 else None)
    if missing := cfg.missing():
        print(f"[ERROR] fill in {', '.join(missing)} in config.env", file=sys.stderr)
        sys.exit(1)
    print(f"AGENT_PORT={cfg.agent_port}")
    print(f"UI_PORT={cfg.ui_port}")
    print(f"CA_FILE={quote(cfg.ca_file)}")
    hosts = {urlparse(u).hostname or "" for u in (cfg.llm_url, cfg.mcp_url, cfg.agentid_token_endpoint)}
    print(f"HOSTS={quote(' '.join(sorted(h for h in hosts if h)))}")
