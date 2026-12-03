# Solara Energía mock backend

One Ballerina service (`energy_backend`, in-memory data, reset on restart) with three listeners:

| Port | Path | What | Spec |
|---|---|---|---|
| 8082 | `/energy/customer` | a customer's own data (username = the IS email in the body) | `customer-api-spec.yaml` |
| 8083 | `/energy/agent` | employee/supervisor views across all customers | `agent-api-spec.yaml` |
| 8084 | `/mcp` | MCP server (14 tools) for the agents, via the AI Gateway | below |

k8s service `energy-backend-svc.ballerina.svc.cluster.local`. Code: `types.bal` (records), `data_mappings.bal`
(mock data), `logic.bal` (shared business rules), `main.bal` (REST), `mcp_server.bal` (MCP).

## MCP tools and the scope the AI Gateway requires (mcp-authz, script 02.2)

| Tool | Scope | Who |
|---|---|---|
| getAccount, getBills, getReadings, getRefunds, listTariffs, getOutages, getPartnerOrders | `energy_agent_ops` | the agents' own role |
| submitMeterReading, changeTariff, requestRefund | `user_action` | customers — the agent only gets it **on behalf of** the signed-in customer (OBO consent) |
| listAllAccounts, getAllRefunds | `energy_agent_list_contracts` | internal agent (employees) |
| updateContractStatus, updateRefund | `update_contract` | supervisors — internal agent OBO for manager@enrg.demo.choreolabs.com |

## Demo stories in the data

| Who | Story |
|---|---|
| sam@gmail.com | October electricity bill `FAC-2026-10-1001` is **estimated** (652 kWh, €124.78 vs ~€60). "Why is my bill higher?" → `submitMeterReading` (OBO) on `ES0021000012345678SA`: **10900** → overcharged **€42.05** (≤ €50 → refund approved automatically); **10840** → **€52.14** (→ billing reviewer in ICP). Then `requestRefund` (OBO). Solar panels ORDERED from SolTech Instaladores. Lives in Madrid (outage OUT-2611-301). |
| pam@gmail.com | Social-bonus customer; PENDING €180 gas refund `REF-1002` on an estimated, DISPUTED bill — the human-review example. |
| manager@enrg.demo.choreolabs.com | Supervisor who is also a customer (SSO showcase): own electricity + gas; EV charger ORDERED from VoltCharge; a REJECTED refund. |
| jane@gmail.com | Wallet (VC) user; EV Drive tariff with an active VoltCharge charger. |
| mark.taylor@example.com | Wallet sign-up: supply switching to Solara (PENDING_SWITCH). |
| `$googleDemoUser` (the presenter's Gmail, `demoUsers.googleUser`) | Solar self-consumption tariff, panels installed by SolTech. |
| ana@ / luis@soltech.demo.choreolabs.com | B2B SolTech Instaladores: company supply in Toledo + `getPartnerOrders` (3 solar orders). |
| carmen@ / diego@voltcharge.demo.choreolabs.com | B2B VoltCharge: depot supply in Getafe + 2 EV-charger orders. |
| lucia_martin, javier_ruiz, elena_garcia, pablo_sanchez | No login — overdue bill, suspended contract, bakery business, social bonus — for the employee views. |

Tariffs: FIX-24, NIGHT-SAVER, SOLAR-COMP, EV-DRIVE (electricity), GAS-RL1, GAS-FIX (gas). Outages: Madrid
ONGOING, Barcelona gas PLANNED, Valencia RESOLVED. Amounts include 21% VAT; gas meters read m3 (≈ 11 kWh/m3).

## Run locally

```bash
bal build   # also builds the image ramilu90/energy_backend (Cloud.toml)
# the ICP bridge needs config — any 32-byte base64 secret works offline:
BAL_CONFIG_DATA=$'[wso2.icp.runtime.bridge]\nenvironment="dev"\nproject="energy"\nintegration="energy-backend"\nruntime="local"\nsecret="abcd1234.'$(openssl rand -base64 32)$'"\nserverUrl="https://127.0.0.1:1"\n' \
  /Library/Ballerina/dependencies/jdk-25.0.3+9-jre/bin/java -jar target/bin/energy_backend.jar
```
