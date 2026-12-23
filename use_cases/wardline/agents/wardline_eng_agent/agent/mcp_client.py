"""A small MCP client (streamable HTTP, JSON-RPC) for the Agent Manager MCP proxy.

Kept to initialize / tools/list / tools/call on purpose: when the gateway refuses a tool (403 because the Agent ID
token lacks the tool's scope), that arrives as a plain HTTP error, not as a JSON-RPC message, and the agent must
show it as "refused by Agent Manager" rather than crash a generic SDK session.
"""

from __future__ import annotations

import json
from typing import Any

import httpx

from config import Config

PROTOCOL = "2025-06-18"


class Refused(Exception):
    """The gateway refused the call (HTTP 401/403)."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status


def _parse(resp: httpx.Response) -> dict:
    if resp.headers.get("content-type", "").startswith("text/event-stream"):
        for line in resp.text.splitlines():
            if line.startswith("data:"):
                return json.loads(line[5:].strip())
        return {}
    return resp.json() if resp.content else {}


class McpSession:
    def __init__(self, cfg: Config, token: str) -> None:
        self._url = cfg.mcp_url
        self._name = cfg.agent_id
        self._client = httpx.AsyncClient(timeout=60, verify=cfg.ssl_context)
        self._headers = {
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        self._id = 0

    async def __aenter__(self) -> "McpSession":
        await self._rpc("initialize", {"protocolVersion": PROTOCOL, "capabilities": {},
                                       "clientInfo": {"name": self._name, "version": "1.0"}})
        await self._post({"jsonrpc": "2.0", "method": "notifications/initialized"})
        return self

    async def __aexit__(self, *exc: Any) -> None:
        await self._client.aclose()

    async def _post(self, body: dict) -> httpx.Response:
        resp = await self._client.post(self._url, headers=self._headers, json=body)
        if resp.status_code in (401, 403):
            try:
                msg = resp.json().get("message") or resp.text
            except ValueError:
                msg = resp.text
            raise Refused(resp.status_code, msg[:300])
        resp.raise_for_status()
        if sid := resp.headers.get("mcp-session-id"):
            self._headers["Mcp-Session-Id"] = sid
        return resp

    async def _rpc(self, method: str, params: dict) -> dict:
        self._id += 1
        data = _parse(await self._post({"jsonrpc": "2.0", "id": self._id, "method": method, "params": params}))
        if "error" in data:
            raise RuntimeError(data["error"].get("message", str(data["error"])))
        return data.get("result", {})

    async def list_tools(self) -> list[dict]:
        return (await self._rpc("tools/list", {})).get("tools", [])

    async def call_tool(self, name: str, arguments: dict) -> str:
        result = await self._rpc("tools/call", {"name": name, "arguments": arguments})
        text = "\n".join(c.get("text", "") for c in result.get("content", []) if c.get("type") == "text")
        if result.get("isError"):
            raise RuntimeError(text or "tool error")
        return text
