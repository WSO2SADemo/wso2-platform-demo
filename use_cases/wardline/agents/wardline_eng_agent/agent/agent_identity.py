"""Agent ID: the agent's own OAuth identity, issued by Agent Manager.

Agent Manager registers every agent as an OAuth client in the environment's ThunderID (default-idp). The agent asks
for a token with client_credentials, naming the MCP server it is about to call as the RFC 8707 resource: ThunderID
then grants only the scopes that the roles assigned to this agent (Agent Manager → Agent ID → Roles) hold on that
MCP server. A fresh token is minted for every chat turn, so assigning or removing a role in the console changes the
very next answer, which is what the demo shows.
"""

from __future__ import annotations

import base64
import json
import logging

import httpx

from config import Config

log = logging.getLogger("agent")


def claims(jwt: str) -> dict:
    try:
        part = jwt.split(".")[1]
        return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
    except Exception:  # noqa: BLE001 - opaque token
        return {}


async def mint_token(cfg: Config) -> dict:
    """{'access_token', 'scope', 'expires_in'} for the MCP server, from the agent's Agent ID client."""
    async with httpx.AsyncClient(timeout=15, verify=cfg.ssl_context) as client:
        r = await client.post(
            cfg.agentid_token_endpoint,
            auth=(cfg.agentid_client_id, cfg.agentid_client_secret),
            data={"grant_type": "client_credentials", "scope": cfg.agentid_scopes, "resource": cfg.mcp_url},
        )
        r.raise_for_status()
        data = r.json()
    granted = data.get("scope") or claims(data["access_token"]).get("scope", "")
    log.info("Agent ID token for %s: scope=%r expires_in=%s", cfg.mcp_url, granted, data.get("expires_in"))
    return {**data, "scope": granted}
