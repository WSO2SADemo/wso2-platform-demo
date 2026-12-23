"""The agent's HTTP API: an externally hosted agent that runs on your own machine.

Its LLM, its MCP server, its identity and its traces come from WSO2 Agent Manager (see config.example.env).
The UI (../ui) is a separate app that calls this API; any other client can too.

  GET  /health
  GET  /info     name, sample questions and wiring (URLs, client ID; never a secret) for the UI
  POST /chat     {message, sessionId} → {message, trace, scope}
  GET  /tokens   the agent's latest Agent ID token (header.payload only, never the signature)
  POST /reset    {sessionId} forget a conversation

Listens on 127.0.0.1 (start.sh): there is no login, so it must not be reachable from the network.
"""

from __future__ import annotations

import getpass
import logging
import os

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

import tracing
from config import Config

logging.basicConfig(level=os.environ.get("LOG_LEVEL", "INFO"), format="%(asctime)s %(levelname)s %(name)s %(message)s")

cfg = Config.load()
if missing := cfg.missing():
    raise SystemExit(f"Missing settings in config.env: {', '.join(missing)} (see config.example.env)")
tracing.init(cfg.agent_id, cfg.otel_endpoint, cfg.otel_api_key)

from agent import Agent  # noqa: E402 - after tracing.init so Traceloop instruments the OpenAI SDK first
from agent_identity import mint_token  # noqa: E402

agent = Agent(cfg)
app = FastAPI(title=cfg.agent_name)
app.add_middleware(  # the UI is served from its own port
    CORSMiddleware,
    allow_origins=[f"http://localhost:{cfg.ui_port}", f"http://127.0.0.1:{cfg.ui_port}"],
    allow_methods=["GET", "POST"],
    allow_headers=["Content-Type"],
)


class ChatIn(BaseModel):
    message: str
    sessionId: str = "default"


class ResetIn(BaseModel):
    sessionId: str = "default"


@app.get("/health")
async def health() -> dict:
    return {"status": "ok", "tracing": bool(cfg.otel_api_key)}


@app.get("/info")
async def info() -> dict:
    return {"name": cfg.agent_name, "agent_id": cfg.agent_id, "samples": cfg.sample_questions,
            "llm_url": cfg.llm_url, "model": cfg.model, "mcp_url": cfg.mcp_url,
            "client_id": cfg.agentid_client_id, "token_endpoint": cfg.agentid_token_endpoint,
            "requested_scopes": cfg.agentid_scopes, "tracing": bool(cfg.otel_api_key),
            "repo": f"{cfg.github_owner}/{cfg.github_repo}" if cfg.github_owner and cfg.github_repo else ""}


@app.post("/chat")
async def chat(body: ChatIn) -> dict:
    return await agent.chat(body.sessionId, body.message.strip()[:4000], getpass.getuser())


@app.post("/reset")
async def reset(body: ResetIn) -> dict:
    agent.history.pop(body.sessionId, None)
    return {"ok": True}


@app.get("/tokens")
async def tokens(fresh: bool = False) -> dict:
    if fresh or not agent.last_token:
        tok = await mint_token(cfg)
        agent.last_token = {"jwt": tok["access_token"], "scope": tok["scope"]}
    last = agent.last_token
    return {"agent_jwt": ".".join(last["jwt"].split(".")[:2]), "scope": last["scope"]}
