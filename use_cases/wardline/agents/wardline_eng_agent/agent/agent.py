"""The agent: an OpenAI tool-calling loop whose LLM, tools and identity all come from Agent Manager.

  LLM      the agent's LLM configuration: its own proxy on the Agent Manager gateway in front of an LLM provider
           (header API-Key = the configuration's gateway key; the gateway adds the provider's real key)
  Tools    the MCP server on the same gateway
  Identity Agent ID: a client_credentials token minted for the MCP server every turn; the gateway lets a tool run
           only if the token carries the tool's scope, i.e. only if a role holding that scope is assigned to this
           agent in Agent Manager → Agent ID → Roles

To build your own agent, this file is the place to start: change the prompt (or SYSTEM_PROMPT in config.env),
the loop, or swap in your agent framework; keep mint_token() + McpSession for the Agent Manager side.
"""

from __future__ import annotations

import json
import logging
import time
from collections import defaultdict
from typing import Any

import httpx
from openai import AsyncOpenAI

import tracing
from agent_identity import mint_token
from config import Config
from mcp_client import McpSession, Refused

log = logging.getLogger("agent")

MAX_STEPS = 8
MAX_HISTORY = 20
MAX_TOOL_TEXT = 12000

DEFAULT_PROMPT = """You are {name}. You answer with the tools of the MCP server you are connected to.
Use the tools to find facts; do not make them up. Keep answers short and concrete, and cite links and identifiers
(issue numbers, IDs) that the tools return."""

GITHUB_PROMPT = """
The tools are GitHub tools. You work on the GitHub repository {owner}/{repo}: its issues, pull requests, commits,
releases and code. Always pass owner="{owner}" and repo="{repo}" unless the user names another repository.
When a list of issues is asked for, show open issues only unless the user asks for closed ones too."""

WRITE_PROMPT = """
When the user asks you to change something (create, comment, close, update), call the tool straight away with the
details the user gave; do not ask for confirmation and do not assume you lack permission: the gateway decides.
If a tool result starts with "REFUSED", report the refusal as the result says; never retry it or pretend it worked."""


def system_prompt(cfg: Config) -> str:
    if cfg.system_prompt:
        return cfg.system_prompt
    prompt = DEFAULT_PROMPT.format(name=cfg.agent_name)
    if cfg.github_owner and cfg.github_repo:
        prompt += GITHUB_PROMPT.format(owner=cfg.github_owner, repo=cfg.github_repo)
    return prompt + WRITE_PROMPT


class Agent:
    def __init__(self, cfg: Config) -> None:
        self.cfg = cfg
        self.llm = AsyncOpenAI(
            base_url=cfg.llm_url,
            api_key=cfg.llm_api_key,  # also sent as Authorization; the gateway replaces it with the provider key
            default_headers={"API-Key": cfg.llm_api_key},
            http_client=httpx.AsyncClient(timeout=90, verify=cfg.ssl_context),
        )
        self.history: dict[str, list[dict]] = defaultdict(list)
        self.last_token: dict[str, Any] = {}

    async def chat(self, session_id: str, message: str, user: str) -> dict:
        steps: list[dict] = []
        with tracing.agent_span(self.cfg.agent_id, session_id, user, message) as span:
            try:
                answer = await self._run(session_id, message, steps)
            except Exception as e:  # noqa: BLE001 - shown to the user, recorded on the span
                log.exception("chat turn failed")
                answer = f"Something went wrong: {e}"
                tracing.set_error(span, e)
            tracing.set_output(span, answer)
        return {"message": answer, "trace": steps, "scope": self.last_token.get("scope", "")}

    async def _run(self, session_id: str, message: str, steps: list[dict]) -> str:
        # 1. A fresh Agent ID token for this turn: a role change in Agent Manager applies from the next question.
        tok = await mint_token(self.cfg)
        self.last_token = {"jwt": tok["access_token"], "scope": tok["scope"], "minted_at": int(time.time())}
        steps.append({"tool": "Agent ID token", "identity": self.cfg.agent_id,
                      "status": "ok", "detail": tok["scope"] or "no scopes"})
        history = self.history[session_id]
        history.append({"role": "user", "content": message})
        # 2. The MCP server's tools, called with that token.
        async with McpSession(self.cfg, tok["access_token"]) as mcp:
            tools = [{"type": "function", "function": {
                "name": t["name"], "description": (t.get("description") or "")[:1000],
                "parameters": t.get("inputSchema") or {"type": "object", "properties": {}}}}
                for t in await mcp.list_tools()]
            # The token's scopes are deliberately NOT in the prompt: the model must try, and the gateway decide.
            msgs: list[dict] = [{"role": "system", "content": system_prompt(self.cfg)}, *history[-MAX_HISTORY:]]
            # 3. The tool-calling loop over the LLM configuration.
            for _ in range(MAX_STEPS):
                resp = await self.llm.chat.completions.create(model=self.cfg.model, messages=msgs, tools=tools or None)
                choice = resp.choices[0].message
                if not choice.tool_calls:
                    answer = choice.content or ""
                    history.append({"role": "assistant", "content": answer})
                    return answer
                msgs.append(choice.model_dump(exclude_none=True))
                for call in choice.tool_calls:
                    result = await self._tool(mcp, call.function.name, call.function.arguments, steps)
                    msgs.append({"role": "tool", "tool_call_id": call.id, "content": result})
        return "I stopped after too many steps; try a narrower question."

    async def _tool(self, mcp: McpSession, name: str, raw_args: str, steps: list[dict]) -> str:
        try:
            args = json.loads(raw_args or "{}")
        except json.JSONDecodeError:
            args = {}
        with tracing.tool_span(name, args) as span:
            try:
                text = await mcp.call_tool(name, args)
                steps.append({"tool": name, "identity": "Agent ID", "status": "ok"})
                tracing.set_tool_result(span, text)
                return text[:MAX_TOOL_TEXT]
            except Refused as e:
                steps.append({"tool": name, "identity": "Agent ID", "status": f"refused ({e.status})", "detail": str(e)})
                tracing.set_error(span, e)
                return (f"REFUSED by the Agent Manager gateway (HTTP {e.status}): {e}. The agent's Agent ID token "
                        f"(scopes: {self.last_token.get('scope') or 'none'}) lacks the scope this tool needs. A "
                        "platform engineer can assign a role holding that scope to the agent in Agent Manager → "
                        "Agent ID → Roles.")
            except Exception as e:  # noqa: BLE001 - tool errors go back to the model
                steps.append({"tool": name, "identity": "Agent ID", "status": "error", "detail": str(e)[:200]})
                tracing.set_error(span, e)
                return f"ERROR: {e}"
