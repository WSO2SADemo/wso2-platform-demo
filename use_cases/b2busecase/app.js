// B2B landing app: one button per partner org -> InsurancePortalApp authorize
// request routed straight to that org's login (fidp=OrganizationSSO&orgId=...),
// then PKCE code exchange in the browser and a decoded-token view.
(function () {
  const C = window.B2B_CONFIG;
  const $ = (id) => document.getElementById(id);
  const SS = window.sessionStorage;

  const b64url = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf)))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const rand = (n) => b64url(crypto.getRandomValues(new Uint8Array(n)));
  const sha256 = async (s) => b64url(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
  const decode = (jwt) => {
    try { return JSON.parse(decodeURIComponent(escape(atob(jwt.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"))))); }
    catch (e) { return null; }
  };
  const showError = (msg) => { const e = $("error"); e.textContent = msg; e.hidden = false; };

  async function login(org) {
    const verifier = rand(48), state = rand(16);
    SS.setItem("pkce_verifier", verifier);
    SS.setItem("oauth_state", state);
    SS.setItem("org_key", org ? org.key : "__root__");
    const params = {
      response_type: "code", client_id: C.clientId, redirect_uri: C.redirectUri,
      scope: C.scopes, state, code_challenge: await sha256(verifier), code_challenge_method: "S256",
    };
    // No org -> skip fidp/orgId so this lands on the root tenant's own default login page,
    // instead of being routed straight to a partner org's SSO.
    // orgId alone routes on IS (enhanced organization authentication); fidp=OrganizationSSO is only
    // added when config.js sets orgFidp (legacy federated org login).
    if (org) { if (C.orgFidp !== false) params.fidp = "OrganizationSSO"; params.orgId = org.id; }
    window.location = `${C.baseUrl}/oauth2/authorize?${new URLSearchParams(params)}`;
  }

  function renderChooser() {
    const cards = $("cards");
    C.orgs.forEach((org) => {
      const card = document.createElement("div");
      card.className = "card"; card.style.setProperty("--c", org.color);
      const h = document.createElement("h3"); h.textContent = org.name;
      const p = document.createElement("p"); p.textContent = org.blurb;
      const b = document.createElement("button"); b.textContent = `Sign in to ${org.name}`;
      b.addEventListener("click", () => login(org));
      const hint = document.createElement("div"); hint.className = "hint"; hint.textContent = `Demo user: ${org.user}`;
      card.append(h, p, b, hint); cards.append(card);
    });
    const root = document.createElement("div");
    root.className = "card"; root.style.setProperty("--c", "#334155");
    const rh = document.createElement("h3"); rh.textContent = "Root Organization";
    const rp = document.createElement("p");
    rp.textContent = "Skip the org picker and sign in with the root tenant's own default login page.";
    const rb = document.createElement("button"); rb.textContent = "Sign in with default login";
    rb.addEventListener("click", () => login(null));
    const rhint = document.createElement("div"); rhint.className = "hint"; rhint.textContent = "Root tenant login (no org SSO redirect)";
    root.append(rh, rp, rb, rhint); cards.append(root);
    $("choose").hidden = false;
  }

  async function handleCallback(params) {
    if (params.get("error")) {
      showError(`${params.get("error")}: ${params.get("error_description") || ""}`);
      history.replaceState({}, "", C.redirectUri); return renderChooser();
    }
    if (params.get("state") !== SS.getItem("oauth_state")) {
      showError("State mismatch — start again."); history.replaceState({}, "", C.redirectUri); return renderChooser();
    }
    const res = await fetch(`${C.baseUrl}/oauth2/token`, {
      method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "authorization_code", code: params.get("code"), redirect_uri: C.redirectUri,
        client_id: C.clientId, code_verifier: SS.getItem("pkce_verifier"),
      }),
    });
    const tok = await res.json();
    history.replaceState({}, "", C.redirectUri);
    if (!res.ok) { showError(`Token exchange failed: ${JSON.stringify(tok)}`); return renderChooser(); }
    SS.setItem("id_token", tok.id_token || "");
    renderResult(tok);
  }

  function renderResult(tok) {
    const at = decode(tok.access_token) || {}, id = decode(tok.id_token) || {};
    const pick = (k) => at[k] ?? id[k];
    const org = C.orgs.find((o) => o.key === SS.getItem("org_key"));
    const badge = $("orgBadge");
    badge.textContent = pick("org_name") || (org && org.name) || "root organization (default login)";
    badge.style.setProperty("--c", org ? org.color : "#334155");
    const rows = [
      ["User", pick("username") || pick("email") || pick("sub")],
      // "profile" + "email" scopes (released only if the app lists these attributes as requested)
      ["Name", pick("name") || [pick("given_name"), pick("family_name")].filter(Boolean).join(" ")],
      ["Email", pick("email") && `${pick("email")}${pick("email_verified") === true ? " (verified)" : ""}`],
      ["Username", pick("username") || pick("preferred_username")],
      ["Subject (sub)", pick("sub")],
      ["Organization", pick("org_name")], ["Organization ID", pick("org_id")],
      ["Issuer", pick("iss")], ["Audience", [].concat(pick("aud") || []).join(", ")],
      ["Requested scopes", C.scopes], ["Granted scopes", tok.scope || at.scope],
    ];
    // "roles" scope -> roles claim (ID token; access token only if the app lists roles as an
    // access-token attribute). IS sends one role as a plain string, several as an array.
    const asList = (v) => (v == null || v === "" ? [] : [].concat(v));
    const idRoles = asList(id.roles), atRoles = asList(at.roles);
    const roles = [...new Set([...idRoles, ...atRoles])];
    $("rolesSrc").textContent = roles.length
      ? `From the ${[idRoles.length && "ID token", atRoles.length && "access token"].filter(Boolean).join(" and ")} — roles assigned to this user in ${pick("org_name") || "the organization"}.`
      : 'No "roles" claim in the tokens — the user has no role in this organization, or the "roles" scope was not granted.';
    $("rolesBox").style.setProperty("--c", org ? org.color : "#334155");
    const chips = $("roleChips");
    chips.replaceChildren(...(roles.length
      ? roles.map((r) => Object.assign(document.createElement("span"), { className: "chip", textContent: r }))
      : [Object.assign(document.createElement("span"), { className: "none", textContent: "— none" })]));
    const table = $("claims");
    rows.forEach(([k, v]) => {
      const tr = document.createElement("tr");
      const a = document.createElement("td"), b = document.createElement("td");
      a.textContent = k; b.textContent = v || "— (claim not present)";
      tr.append(a, b); table.append(tr);
    });
    $("accessJson").textContent = JSON.stringify(at, null, 2);
    $("idJson").textContent = JSON.stringify(id, null, 2);
    $("logout").addEventListener("click", () => {
      const hint = SS.getItem("id_token"); SS.clear();
      window.location = `${C.baseUrl}/oidc/logout?` + new URLSearchParams({
        client_id: C.clientId, post_logout_redirect_uri: C.redirectUri, ...(hint ? { id_token_hint: hint } : {}) });
    });
    $("result").hidden = false;
  }

  const params = new URLSearchParams(window.location.search);
  if (params.get("code") || params.get("error")) handleCallback(params); else renderChooser();
})();
