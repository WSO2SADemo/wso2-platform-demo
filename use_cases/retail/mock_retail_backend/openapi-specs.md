# Nordvik Studio mock backend

One Ballerina service (`retail_backend`, in-memory data, reset on restart) with three listeners:

| Port | Path | What | Spec |
|---|---|---|---|
| 8082 | `/retail/customer` | a customer's own member record, orders and returns (username = the IS email in the body), catalogue search | `customer-api-spec.yaml` |
| 8083 | `/retail/agent` | Returns Agent / Store Finance views across all customers | `agent-api-spec.yaml` |
| 8084 | `/mcp` | MCP server (10 tools) for the agents, via the AI Gateway | below |

k8s service `retail-backend-svc.ballerina.svc.cluster.local`. Code: `types.bal` (records), `data_mappings.bal`
(catalogue + mock data), `logic.bal` (shared business rules), `main.bal` (REST), `mcp_server.bal` (MCP).

Deliberately small: **orders and returns only** — no deliveries/tracking, exchanges, loyalty or vouchers, and **no date
windows** (see `use_cases/retail/DESIGN.md`).

## Rules (fictional — the RAG Customer Care Guide must say the same)

| Rule | Value |
|---|---|
| Receipt | the order number (`NV-` + 4 digits); a return must name one of the customer's **own** orders |
| Return checks | item is on that order · item not returned already (return status NONE) · amount > €0 and ≤ the price paid (default: the price paid) · reason DAMAGED, WRONG_ITEM, NOT_AS_DESCRIBED or CHANGED_MIND |
| Pickup | online orders → collected by **SwiftParcel Logistics**; store orders → back to any store |
| Refund decision | not the backend's: the return-refund workflow refunds **≤ €100 automatically**, larger amounts → Returns Agent → Store Finance |
| Purchases | one SKU + size per order, paid with the card on file; fails when that size is sold out |

## MCP tools and the scope the AI Gateway requires (mcp-authz, script 02.2)

| Tool | Scope | Who |
|---|---|---|
| getMember, getOrders, getReturns, searchProducts, getPartnerRecords | `retail_agent_ops` | the agents' own role |
| placeOrder, startReturn | `user_action` | customers — the agent only gets it **on behalf of** the signed-in customer (OBO consent) |
| listAllOrders, getAllReturns | `retail_agent_list_returns` | internal agent (Returns Agents) |
| updateReturnStatus | `update_return` | Store Finance — internal agent OBO for manager@nvk.demo.choreolabs.com |

## Demo stories in the data

| Who | Story |
|---|---|
| sam@gmail.com (NV40218573) | `NV-1042` online: Organic Cotton T-shirt **€39** — *"wrong colour"* → `startReturn` (OBO) → ≤ €100 → **refunded automatically**. `NV-1057` online: Wool Blend Coat **€249** — *"arrived with a torn seam"* → Returns Agent (asks for a photo) → Store Finance. `NV-0988` store: Linen Shirt already **RETURNED** → a second return is rejected. Pam's `NV-1063` → rejected (not his receipt). *"Linen Shirt in white, size M?"* → `searchProducts` → *"buy it"* → `placeOrder` (OBO). |
| pam@gmail.com | Leather Ankle Boots €159, DAMAGED: PENDING return `RET-1002` — the human-review example. |
| manager@nvk.demo.choreolabs.com | Store Finance who is also a customer (SSO showcase): a REJECTED €129 rain-jacket return (CHANGED_MIND). |
| jane@gmail.com | Wallet (VC) user; bought in the Riga franchise store (Baltic Fashion Franchise). |
| mark.taylor@example.com | Wallet sign-up: PENDING_REGISTRATION, no orders yet. |
| rami.desilva@gmail.com | Tallinn franchise order; an online rain jacket REFUNDED (NOT_AS_DESCRIBED, collected by SwiftParcel). |
| ana@ / luis@swiftparcel.demo.choreolabs.com | B2B SwiftParcel Logistics: `getPartnerRecords` = every return pickup of an online order. |
| carmen@ / diego@balticfashion.demo.choreolabs.com | B2B Baltic Fashion Franchise: `getPartnerRecords` = the orders of its Riga and Tallinn stores. |
| lucia_martin, jonas_weber, elena_rossi, pieter_devries | No login — a PENDING €45 wrong-size return, an APPROVED €249 damaged coat, a REFUNDED sweater, a franchise order — for the employee views. |

New order and return numbers continue from 2001 (`NV-2001`, `RET-2002`, …) and restart with the data.

## Run locally

```bash
bal build   # also builds the image ramilu90/retail_backend (Cloud.toml)
# the ICP bridge needs config — any 32-byte base64 secret works offline (startup waits ~35 s for the heartbeat):
BAL_CONFIG_DATA=$'[wso2.icp.runtime.bridge]\nenvironment="dev"\nproject="retail"\nintegration="retail-backend"\nruntime="local"\nsecret="abcd1234.'$(openssl rand -base64 32)$'"\nserverUrl="https://127.0.0.1:1"\n' \
  /Library/Ballerina/dependencies/jdk-25.0.3+9-jre/bin/java -jar target/bin/retail_backend.jar
```
