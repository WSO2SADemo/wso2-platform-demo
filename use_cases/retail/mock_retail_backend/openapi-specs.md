# Nordvik Studio mock backend

One Ballerina service (`retail_backend`, in-memory data, reset on restart) with three listeners:

| Port | Path | What | Spec |
|---|---|---|---|
| 8082 | `/retail/customer` | a retailpayer's own data (username = the IS email in the body) | `customer-api-spec.yaml` |
| 8083 | `/retail/agent` | retail officer / supervisor views across all retailpayers | `agent-api-spec.yaml` |
| 8084 | `/mcp` | MCP server (14 tools) for the agents, via the AI Gateway | below |

k8s service `retail-backend-svc.ballerina.svc.cluster.local`. Code: `types.bal` (records), `data_mappings.bal`
(mock data + the retail rules' constants), `logic.bal` (shared business rules), `main.bal` (REST), `mcp_server.bal` (MCP).

## Retail rules (fictional — the RAG Retailpayer Guide must say the same)

| Rule | Value |
|---|---|
| Income-retail bands (marginal, on gross income) | 0% up to €12,000 · 20% €12,000–30,000 · 30% €30,000–60,000 · 40% above €60,000 |
| Deductions (share of eligible expenses off the retail, cap per return) | MEDICAL 15% / €1,500 · HOME_OFFICE 30% / €3,000 · EDUCATION 15% / €800 · DONATIONS 25% / €1,000 · PENSION 20% / €1,200 · CHILDCARE 20% / €1,000 |
| Amendments | returns from retail year 2025 on, not CLOSED or UNDER_REVIEW; 2025 amendments close 31 Dec 2026 |
| Refund requests | on an ASSESSED or AMENDED return, > €0 and ≤ the retail paid that year, one PENDING request per return; the refund workflow pays ≤ €500 automatically |
| Payment plans | OPEN/OVERDUE assessment with a balance, 2–12 monthly instalments (first on the 15th of next month); ≤ €5,000 active at once, above → a retail officer approves |

`incomeRetailEur`, each deduction's `creditEur`, `retailDueEur` and `resultEur` are recomputed from these rules at start-up and
on every amendment, so the seeded returns cannot drift from them.

## MCP tools and the scope the AI Gateway requires (mcp-authz, script 02.2)

| Tool | Scope | Who |
|---|---|---|
| getRetailpayer, getReturns, getAssessments, getRefunds, listDeductions, getDeadlines, getPartnerClients | `retail_agent_ops` | the agents' own role |
| fileAmendment, requestPaymentPlan, requestRefund | `user_action` | retailpayers — the agent only gets it **on behalf of** the signed-in retailpayer (OBO consent) |
| listAllRetailpayers, getAllRefunds | `retail_agent_list_assessments` | internal agent (retail officers) |
| updateAssessmentStatus, updateRefund | `update_assessment` | supervisors — internal agent OBO for manager@nvk.demo.choreolabs.com |

## Demo stories in the data

| Who | Story |
|---|---|
| sam@gmail.com (TIN CT418205736) | 2025 return `TR-2025-1001` ASSESSED: €50,000 gross, €9,600 retail − €300 pension = **€9,300 due = paid**. *"I forgot €2,000 of medical expenses"* → `fileAmendment` (OBO) MEDICAL 2000 → **€300** less retail → `requestRefund` €300 (≤ €500 → paid automatically). *"I forgot my home office — €8,000 of costs"* → HOME_OFFICE 8000 → **€2,400** (→ retail officer in ICP → Revenue Finance). 2024 correction `AS-2024-0877`: **€1,200** due 15 Dec 2026 → `requestPaymentPlan` (6 × €200). Has asked Ledgerline Accountants to act for him (REQUESTED). |
| pam@gmail.com | February instalment debited twice: return result +€180, PENDING refund `REF-1002` — the human-review example. |
| manager@nvk.demo.choreolabs.com | Supervisor who is also a retailpayer (SSO showcase): €72,000 return filed by Ledgerline, donations + pension deductions; a REJECTED €900 refund. |
| jane@gmail.com | Wallet (VC) user; 2025 return FILED, not yet assessed; salary withholding via PayBridge Payroll. |
| mark.taylor@example.com | Wallet sign-up: PENDING_REGISTRATION, no returns yet. |
| rami.desilva@gmail.com | Return filed by Ledgerline; education deduction, €150 refund PAID. |
| ana@ / luis@ledgerline.demo.choreolabs.com | B2B Ledgerline Accountants (retail-agent firm): firm's own return + `getPartnerClients` (5 clients, Sam's REQUESTED). |
| carmen@ / diego@paybridge.demo.choreolabs.com | B2B PayBridge Payroll: firm's own return + 3 payroll clients. |
| lucia_martin, jonas_weber, elena_rossi, pieter_devries | No login — OVERDUE €600, UNDER_AUDIT/DISPUTED €2,200, bakery business, €900 refund APPROVED — for the employee views. |

Deadlines: 2025 amendments close **31 Dec 2026**, December payroll withholding 15 Jan 2027, Q4 VAT 20 Jan 2027,
2026 returns **30 Jun 2027**; notice `NOT-2611-301` (online filing maintenance 29 Nov 2026 22:00–02:00).

## Run locally

```bash
bal build   # also builds the image ramilu90/retail_backend (Cloud.toml)
# the ICP bridge needs config — any 32-byte base64 secret works offline:
BAL_CONFIG_DATA=$'[wso2.icp.runtime.bridge]\nenvironment="dev"\nproject="retail"\nintegration="retail-backend"\nruntime="local"\nsecret="abcd1234.'$(openssl rand -base64 32)$'"\nserverUrl="https://127.0.0.1:1"\n' \
  /Library/Ballerina/dependencies/jdk-25.0.3+9-jre/bin/java -jar target/bin/retail_backend.jar
```
