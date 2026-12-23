"""Traces to Agent Manager.

Traceloop (OpenLLMetry, the library Agent Manager's own Python instrumentation uses) exports OTLP/HTTP to
OTEL_ENDPOINT with header x-amp-api-key and instruments the OpenAI SDK, so every LLM call is a gen_ai span with
model, tokens and messages. On top of that, this module records one agent span per chat turn, tagged with
traceloop.entity.input / traceloop.entity.output (the LLM-judge evaluators score only traces that carry them), and
one span per MCP tool call.
"""

from __future__ import annotations

import json
import logging
from contextlib import contextmanager
from typing import Any, Iterator

from opentelemetry import trace
from opentelemetry.trace import Status, StatusCode

log = logging.getLogger("agent")
MAX_ATTR = 8000
_tracer = trace.get_tracer("agent")


def init(app_name: str, endpoint: str, api_key: str) -> None:
    global _tracer
    if not endpoint or not api_key:
        log.warning("OTEL_ENDPOINT / OTEL_API_KEY not set: no traces to Agent Manager")
        return
    from traceloop.sdk import Traceloop

    Traceloop.init(app_name=app_name, api_endpoint=endpoint, headers={"x-amp-api-key": api_key},
                   telemetry_enabled=False)
    _tracer = trace.get_tracer(app_name)
    log.info("Tracing to Agent Manager: %s", endpoint)


def _text(value: Any) -> str:
    s = value if isinstance(value, str) else json.dumps(value, default=str, ensure_ascii=False)
    return s if len(s) <= MAX_ATTR else s[:MAX_ATTR] + "…"


@contextmanager
def agent_span(agent: str, session_id: str, user: str, message: str) -> Iterator[Any]:
    with _tracer.start_as_current_span(f"invoke_agent {agent}") as span:
        span.set_attributes({
            "gen_ai.operation.name": "invoke_agent",
            "gen_ai.agent.name": agent,
            "gen_ai.conversation.id": session_id,
            "enduser.id": user,
            "traceloop.span.kind": "agent",
            "traceloop.entity.name": agent,
            "traceloop.entity.input": _text({"message": message}),
        })
        yield span


@contextmanager
def tool_span(name: str, args: dict) -> Iterator[Any]:
    with _tracer.start_as_current_span(f"execute_tool {name}") as span:
        span.set_attributes({
            "gen_ai.operation.name": "execute_tool",
            "gen_ai.tool.name": name,
            "traceloop.span.kind": "tool",
            "traceloop.entity.name": name,
            "traceloop.entity.input": _text(args),
        })
        yield span


def set_output(span: Any, answer: str) -> None:
    span.set_attribute("traceloop.entity.output", _text({"answer": answer}))


def set_tool_result(span: Any, text: str) -> None:
    span.set_attribute("traceloop.entity.output", _text(text))


def set_error(span: Any, error: BaseException) -> None:
    span.record_exception(error)
    span.set_status(Status(StatusCode.ERROR, str(error)[:200]))
