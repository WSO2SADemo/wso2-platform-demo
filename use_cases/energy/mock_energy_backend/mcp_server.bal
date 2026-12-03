import ballerina/mcp;

// Solara Energía MCP server (:8084 /mcp), proxied by the AI Gateway (energy-mcp) with per-tool scopes
// (mcp-authz in scripts/02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh):
//   energy_agent_ops            getAccount, getBills, getReadings, getRefunds, listTariffs, getOutages, getPartnerOrders
//   user_action  (customer OBO) submitMeterReading, changeTariff, requestRefund
//   energy_agent_list_contracts listAllAccounts, getAllRefunds
//   update_contract (manager)   updateContractStatus, updateRefund
@mcp:ServiceConfig {
    info: {
        name: "Solara Energia MCP Server",
        version: "1.0.0"
    },
    sessionMode: mcp:STATELESS
}
service mcp:Service /mcp on new mcp:StreamableHttpListener(8084) {

    // ─── Customer read tools (energy_agent_ops) ──────────────────────────────

    @mcp:Tool {
        description: "Get a Solara Energía customer's account for a username (email): customer id, name, segment, social-bonus flag, B2B organization, and every supply point (CUPS, electricity or gas, address, tariff code, contracted power, contract status, add-ons such as solar panels or an EV charger)."
    }
    remote function getAccount(string username) returns Account|string {
        return findAccount(username);
    }

    @mcp:Tool {
        description: "Get a customer's bills, newest first: bill id, CUPS, energy type, billing period, consumption in kWh, whether the bill was based on an ESTIMATED meter reading, amount in EUR incl. 21% VAT, due date and status (PAID, DUE, OVERDUE, DISPUTED). Use it to explain why a bill is higher than usual."
    }
    remote function getBills(string username) returns Bill[]|string {
        return getBillsOf(username);
    }

    @mcp:Tool {
        description: "Get a customer's meter readings, oldest first: CUPS, date, value (kWh for electricity, m3 for gas) and source (ACTUAL, ESTIMATED, CUSTOMER)."
    }
    remote function getReadings(string username) returns MeterReading[]|string {
        return getReadingsOf(username);
    }

    @mcp:Tool {
        description: "Get a customer's refund requests: refund id, bill id, amount in EUR, reason, submitted date and status (PENDING, APPROVED, REJECTED, PAID)."
    }
    remote function getRefunds(string username) returns Refund[]|string {
        return getRefundsOf(username);
    }

    @mcp:Tool {
        description: "List Solara Energía's tariffs: code, name, ELECTRICITY or GAS, description, fixed monthly fee, energy price per kWh, off-peak price (time-of-use tariffs) and solar surplus compensation."
    }
    remote function listTariffs() returns Tariff[] {
        return tariffCatalog.toArray();
    }

    @mcp:Tool {
        description: "Get electricity and gas outages (ONGOING, PLANNED, RESOLVED) with affected postcodes, start time, estimated restore time and description. Pass a city name (e.g. Madrid) or an empty string for all cities."
    }
    remote function getOutages(string city) returns Outage[] {
        return outagesIn(city);
    }

    @mcp:Tool {
        description: "For a B2B partner-organization user (solar installer SolTech Instaladores or EV-charging operator VoltCharge): list the add-on orders their organization installs or operates — customer, city, CUPS, add-on type, status, date and capacity in kW."
    }
    remote function getPartnerOrders(string username) returns PartnerOrder[]|string {
        return partnerOrdersOf(username);
    }

    // ─── Customer actions (user_action — only on the customer's behalf, OBO) ─

    @mcp:Tool {
        description: "Submit a customer's own meter reading for one of their supply points (CUPS): kWh for electricity, m3 for gas. If the last bill used an ESTIMATED reading, the result says how much the customer was overcharged and that they can request a refund of that amount."
    }
    remote function submitMeterReading(string username, string cups, decimal reading) returns string {
        return submitReading(username, cups, reading);
    }

    @mcp:Tool {
        description: "Change the tariff of one of the customer's supply points (CUPS) to a tariff code from listTariffs (it must match the supply point's energy type). Effective from the next billing period."
    }
    remote function changeTariff(string username, string cups, string tariffCode) returns string {
        return changeTariffOf(username, cups, tariffCode);
    }

    @mcp:Tool {
        description: "Request a refund on one of the customer's bills: bill id, amount in EUR (at most the bill amount) and the reason. Creates a PENDING refund request; Solara's refund workflow approves small amounts automatically and sends larger ones to a billing reviewer."
    }
    remote function requestRefund(string username, string billId, decimal amountEur, string reason) returns string {
        SuccessResponse|string r = requestRefundOf(username, billId, amountEur, reason);
        return r is string ? r : r.message;
    }

    // ─── Employee tools (energy_agent_list_contracts / update_contract) ──────

    @mcp:Tool {
        description: "List every Solara Energía customer account with its supply points, tariffs, contract statuses and add-ons. Intended for employees and supervisors."
    }
    remote function listAllAccounts() returns Account[] {
        return accountDatabase.toArray();
    }

    @mcp:Tool {
        description: "List every refund request across all customers (username, name, refund id, bill id, CUPS, amount, reason, date, status), PENDING first. Intended for employees and supervisors."
    }
    remote function getAllRefunds() returns AgentRefund[] {
        return allRefunds();
    }

    @mcp:Tool {
        description: "Update the contract status of a supply point by CUPS: ACTIVE, SUSPENDED, PENDING_SWITCH or TERMINATED. Supervisor (manager) action."
    }
    remote function updateContractStatus(string cups, string status) returns string {
        return updateContract(cups, status);
    }

    @mcp:Tool {
        description: "Update a refund request's status by refund id: PENDING, APPROVED, REJECTED or PAID. Supervisor (manager) action."
    }
    remote function updateRefund(string refundId, string status) returns string {
        return updateRefund(refundId, status);
    }
}
