# Controller patch layer (2026-10-21): the 1.2.1 controller never fills the routing policies'
# `requestModel` system parameter from the provider template for App LLM proxies, so
# model-(weighted-)round-robin and time/cost/semantic/intelligent-model-routing fail to build
# ("'requestModel' ... is required" -> no policy chain -> HTTP 500). These six definitions add a
# schema default {location: payload, identifier: $.model} (= OpenAI template value), which the
# controller applies like any other system-parameter default. Policy CODE is unchanged.
# patch2: + "wso2/defaultValue" pointing at an unset config key, so the controller applies the default.
# NOT IN USE: tried 2026-10-21, the controller still did not supply requestModel, ROLLED BACK to
# wso2demo/ai-gw-routing-gateway-controller:1.2.1. Kept for reference only (docs/README_ai-platform-deployment.md).
FROM wso2demo/ai-gw-routing-gateway-controller:1.2.1
COPY --chmod=0644 policies/ /app/policies/
