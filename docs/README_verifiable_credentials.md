# Verifiable Credentials (OpenID4VCI / OpenID4VP) for the insurance customer portal

> **2026-11-19 — Asgardeo and IS 7.3.0 removed.** WSO2 IS 7.4.0-SNAPSHOT (is740) is the demo's only identity
> provider. Asgardeo/IS 7.3.0 sections below are history: their scripts (`setup_*_asgardeo_app.sh`,
> `configure-asgardeo-key-manager.sh`, `setup_api_portal_publishing_access.sh`, `02-deploy-is.sh`,
> `switch-identity-provider.sh`) and credentials.json sections no longer exist. Identity resources come from
> `scripts/wso2_component_configurations/setup-is-identity-resources.sh`; see `docs/README_is740_deployment.md`.


This guide covers how verifiable credentials (VCs) work, how WSO2 Identity Server 7.4 supports them, what the
Bank of Asgard (BOA) reference sample does, and how to add the same capabilities to the insurance customer
portal on `is740`.

> **Status (2026-10-04): design and setup plan only. Nothing VC-related is deployed yet.**
> Items marked **(planned)** don't exist in the repo yet. Items marked **(manual)** are Console steps that will
> later be scripted. Open decisions are listed at the [end](#open-decisions--todo).

Sources this guide is built from:

| Source | What it is |
|---|---|
| Google Doc [OpenID4VP with WSO2 Identity Server](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM) | The requirements: 4 OpenID4VP use cases on IS 7.4, using Heidi Wallet. Read it with `scripts/tools/read_google_doc.py`; its Console screenshots don't come through. |
| [fcto-demos/bank-of-asgard PR #8](https://github.com/fcto-demos/bank-of-asgard/pull/8) (open, branch `oid4vp-oid4vci-is74`) | BOA sample adding wallet linking, OpenID4VP verification and OpenID4VCI issuance |
| `~/Downloads/BOA-VC-Demo/` | Local copy of PR #8 (`bank-of-asgard-main/`) plus a pre-configured IS pack (`wso2is-7.4.0-SNAPSHOT-demo/`) |
| `~/Downloads/vp-resources/` | The Google Doc's demo resources: the original standalone `verifier-portal`, a stock `asgardeo-react-app` for testing wallet login, and `script/set-ngrok-url.sh` |
| IS docs (`/Users/ramindu/wso2/libs/rfp-tool/docs/is/en/includes/guides/verifiable-credentials/`) | Official OID4VCI guide and the VC template management API spec |

---

## 1. Verifiable credentials in 10 minutes

### 1.1 The three roles

```mermaid
flowchart LR
  ISS["🏛️ ISSUER<br/>signs the credential<br/><i>WSO2 IS: /oid4vci</i>"]
  HOL["📱 HOLDER<br/>wallet app on the phone<br/><i>Heidi, holding Sam's key</i>"]
  VER["🔍 VERIFIER<br/>checks signature,<br/>trusts the issuer<br/><i>WSO2 IS: /openid4vp</i>"]
  APP["🖥️ Relying app<br/>asks for proof, uses result<br/><i>customer portal + VC service</i>"]

  ISS -- "1 issues (OpenID4VCI)" --> HOL
  HOL -- "2 presents (OpenID4VP)" --> VER
  VER -. "3 fetches issuer's public keys (JWKS)<br/>no call about the specific user" .-> ISS
  APP -- "asks IS to verify" --> VER
  APP -. "asks IS for an offer (Policy Card)" .-> ISS
  VER -- "result: VERIFIED + disclosed claims" --> APP
```

In this demo **WSO2 IS plays both the issuer and the verifier**. Your insurance app doesn't do any
cryptography; it **asks** IS (for an offer, or for a verification) and **uses the result**.

| Role | Who, in this setup |
|---|---|
| Issuer | WSO2 IS 7.4, `https://<domain>/oid4vci` |
| Holder | Sam, through Heidi Wallet on the phone |
| Verifier | WSO2 IS 7.4, `https://<domain>/openid4vp` + verification API |
| Relying app | **Customer portal** (UI: buttons, shows the QR, shows the result) + **insurance VC verifier service** (backend: holds the M2M secret, calls IS) |

- **Issuer** creates a credential: a signed document of claims about the user, such as name, email or address.
  In this demo **WSO2 IS is the issuer** (`https://<is-host>/oid4vci`).
- **Holder** is the user, and the credential lives in their **wallet app** (Heidi, Lissi, Inji). The wallet
  holds a private key the credential is bound to, so a copied credential can't be replayed without that key.
- **Verifier** asks the holder to prove something and checks the answer. In this demo **WSO2 IS is also the
  verifier**: it creates the request, receives the wallet's answer and checks it. Your application then reads
  the result from IS.

The point of this model is that the verifier trusts the issuer's signature, not a live call to the issuer.
The user carries their proof with them and decides what to share.

### 1.2 Vocabulary

| Term | Meaning |
|---|---|
| **VC (verifiable credential)** | The signed document, e.g. "Person Identity: given_name=Sam, family_name=…, email=sam@gmail.com". |
| **SD-JWT VC (`dc+sd-jwt`)** | The credential format used here. A JWT where each claim is salted and hashed, so the holder can **selectively disclose** only some claims (e.g. share email but not date of birth). IS also supports `jwt_vc_json`, which has no selective disclosure. |
| **`vct`** | "Verifiable credential type" inside an SD-JWT, e.g. `person-identity`. Verifiers request credentials by this type. |
| **Holder binding (`cnf`)** | The credential contains the wallet's public key (`cnf.jwk`). When presenting, the wallet signs with the matching private key. That proves the presenter is the holder. |
| **Key-binding JWT (KB-JWT)** | The wallet's signature over the presentation, including the verifier's `nonce` and `audience`. It prevents replay. It appears as `keyBinding` in IS's result. |
| **VP (verifiable presentation)** | What the wallet sends the verifier: one or more credentials, only the disclosed claims, plus the KB-JWT. |
| **Credential template** (IS) | IS's definition of a credential it can issue: identifier (which becomes the OAuth `scope`), display name, format and which user attributes go into it. |
| **Credential offer** | A link (`openid-credential-offer://?credential_offer_uri=…`) that starts issuance in the wallet. It's usually shown as a QR code. |
| **Presentation definition** (IS) | The verifier's "what I want": credential type, which claims, required or optional, and **trusted issuers**. IS turns it into a **DCQL** query (Digital Credentials Query Language) in the request it sends to the wallet. |
| **Trusted issuer** | Configured on a presentation definition: the issuer URL (`iss`) plus how to get its keys (JWKS URI or a PEM). A credential from any other issuer is rejected. |
| **Digital Wallet connection** (IS) | An IS identity provider whose authenticator is "Wallet (OpenID4VP)" (`VPAuthenticator`). It turns a successful presentation into a **login**. |
| **Digital Wallet application** (IS) | The OAuth client that represents the wallet app in **issuance**. Each wallet needs a **specific client ID**, see Step 5.2 of the runbook. |

### 1.3 The two protocols

**OpenID4VCI: getting a credential into the wallet**. This is the **issuance** part. The participants are
your actual components, shown for the Policy Card (runbook Step 11/12):

```mermaid
sequenceDiagram
    autonumber
    actor Sam as Sam (Mac browser)
    participant CP as Customer portal (UI)
    participant VS as VC verifier service (backend)
    participant W as Heidi Wallet (phone)
    participant IS as WSO2 IS (issuer)
    Sam->>CP: click "Add policy card to wallet"
    CP->>VS: POST /vc/issue/policy-card
    VS->>IS: write policy_* to Sam (SCIM PATCH, M2M token)
    Note over VS: reuse the template's saved offer link (created once at setup)
    VS-->>CP: openid-credential-offer://?credential_offer_uri=https://IS/oid4vci/credential-offer/{offerId}
    CP-->>Sam: show it as a QR
    Note over CP,IS: from here on the portal and service are out of the loop: wallet ↔ IS only
    W->>IS: scan QR → GET credential offer + /oid4vci/.well-known/openid-credential-issuer
    W->>IS: GET /.well-known/oauth-authorization-server
    W->>IS: (PAR) + /oauth2/authorize  scope=insurance-policy, client_id=<Heidi's fixed client id>
    IS->>W: login page (in the wallet's in-app browser) + consent
    IS->>W: redirect to wallet callback with auth code
    W->>IS: POST /oauth2/token (code + PKCE) → access token
    W->>IS: POST /oid4vci/nonce → c_nonce
    W->>IS: POST /oid4vci/credential (AT + proof JWT signed with wallet key over c_nonce)
    IS->>W: signed SD-JWT VC (bound to the wallet key)
```

Where the offer QR comes from:
- **Person Identity** (Step 5, before the demo): no app. You copy the offer URL from the Console and make the
  QR yourself. In real life a government would issue this one.
- **Policy Card** (Steps 11–12): the customer portal shows it. The link is the template's **one saved offer**,
  created once at setup and the same for every customer (see [Reusing the offer](#reusing-the-offer)).

The portal only *displays* the offer. The credential itself goes from IS straight to the wallet.

The user logs in to IS **inside the wallet** during issuance. The credential is built from that user's profile
attributes, so whoever logs in at step 10 gets a credential about themselves.

> **Roadmap (from the scenario author, 2026-10):** logging in again inside the wallet to receive a credential is
> clumsy. A **passkey-based** login for this step has been requested and is being built, expected in about 3
> weeks. Issuance itself has been supported since IS 7.3; OpenID4VP (presentation) is new in 7.4.

**OpenID4VP: proving something from the wallet**. This is the **verification** part, with IS acting as
verifier. Shown for "verify identity before filing a claim" (use case 4, runbook Steps 7 and 12):

```mermaid
sequenceDiagram
    autonumber
    actor Sam as Sam (Mac browser)
    participant CP as Customer portal (UI)
    participant VS as VC verifier service (backend)
    participant IS as WSO2 IS (verifier)
    participant W as Heidi Wallet (phone)
    Sam->>CP: click "Verify identity to file a claim"
    CP->>VS: POST /vc/verify {personal-data-verification}
    VS->>IS: POST /api/server/v1/openid4vp/vc-verifications {presentationDefinitionIdentifier}  (M2M token)
    IS-->>VS: {requestId, walletUrl = openid4vp://?client_id=x509_san_dns:…&request_uri=https://IS/openid4vp/v1/request/{requestId}}
    VS-->>CP: walletUrl
    CP-->>Sam: show it as a QR
    W->>IS: scan QR → GET request_uri → signed request (DCQL query, nonce, response_uri)
    W->>W: Sam picks the credential, approves the disclosed claims
    W->>IS: POST /openid4vp/v1/response (direct_post) → VP token
    IS->>IS: verify issuer signature (trusted issuer JWKS), holder binding, nonce/audience, expiry
    loop every ~2s (portal asks VS, VS asks IS)
      VS->>IS: GET /api/server/v1/openid4vp/vc-verifications/{requestId}
      IS-->>VS: status ACTIVE | VERIFIED | FAILED (+ presentation with disclosed claims)
    end
    VS-->>CP: VERIFIED + claims → unlock the claim form
```

So "your app" is **two pieces**:
- The **customer portal** is the face: the button, the QR and the result.
- The **VC verifier service** is the backend that talks to IS. It has to be separate because the portal is a
  static browser app and can't hold the M2M client secret.

In the first test (Step 7) the vp-resources **verifier portal** on `localhost:3001` plays both pieces at once.
BOA's two verifier apps are the same idea.

Notice that **the wallet talks to IS directly**: it fetches the request and posts the presentation. The portal
and the VC service never touch the cryptography. It only starts the request and reads the result. That is also why **IS must be
reachable from the phone over public HTTPS**, and why every URL the wallet sees contains IS's configured
hostname.

### 1.4 The three ways IS uses a presentation

| Mode | What happens | Where configured | App code needed |
|---|---|---|---|
| **Login** | A "Sign in with Personal Wallet" option on the IS login page shows a QR code (`wallet_login.jsp`). Once verified, the subject attribute (e.g. email) is matched to a user. Optionally JIT-provisions the user. | Digital Wallet connection + app Login Flow | None |
| **Self-registration** | The "Basic + Wallet" registration flow: the presentation fills in the new user's profile. | Flows → Registration | None |
| **Standalone verification** | Your app calls the verification API and decides what to do with the result. | Presentation definition + an M2M app with `internal_vc_verification_create` and `internal_vc_verification_view` | Yes: a verifier service |

---

### 1.4b The simulated government: Gov Digital-ID portal

The **Person Identity** credential stands in for a **government ID**. In reality a government issuer, behind its
own eID login, would issue it, and the insurer's IS would only **trust** it. With one IS in the cluster, the same IS
plays the government, and a small portal makes that visible:

| | |
|---|---|
| URL | `https://gov-id.demo.choreolabs.com` ("National Digital ID Agency", fictional) |
| Code / deploy | `use_cases/sample_ui_apps/gov-id-portal/` · `use_cases/sample_ui_apps/gov-id-portal/deploy.sh` |
| Login | IS app **GovIdPortalApp** (SPA, PKCE, password only; the stand-in for a national eID login) |
| Shows | The citizen's identity record (from the ID token), then the **Add to wallet** QR for the `person-identity` offer, created once and reused (`credentials.json → IdentityServer740.vc.offers.person-identity`) |

Later, the **separate issuers** extension moves the government to its own IS. The insurer then changes only its
trusted issuer.

### 1.4c Two root organizations: `gov` (issuer) and `carbon.super` (insurer), since 2026-10-05

Root organizations are **tenants**: isolated users, apps, keys and endpoints (`/t/<domain>/…`). There's no built-in sign-in
across tenants. The "government" now lives in its own root organization on the same IS:

| | `gov` (National Digital ID Agency) | `carbon.super` (insurer) |
|---|---|---|
| Console / admin | `https://<domain>/t/gov/console` · `admingov` (API: `admingov@gov`) | `https://<domain>/console` · `admin` |
| Users | Citizens `sam@gmail.com`, `jane@gmail.com`, `mark.taylor@example.com` | Customers. Jane and Mark only appear via JIT or self-registration (Steps 9–10). |
| VC role | **Issuer:** template `person-identity`, offer, Heidi Wallet app (same fixed client ID; client IDs are unique **per tenant**), GovIdPortalApp | **Verifier:** `personal-data-verification` trusts **only** `https://<domain>/t/gov/oid4vci` (PEM `generic_keystores_secrets/is740/gov-vc-issuer-signing-cert.pem`, `CN=gov`, gov's own RSA key, valid to 2036). Later also the issuer of the Policy Card. |
| Issuer URL | `https://<domain>/t/gov/oid4vci` | `https://<domain>/oid4vci` |

No deletions in `gov` are needed for the demos. To re-run JIT or registration, delete only the provisioned user in
`carbon.super`. Tenants unload after 30 min idle, so the first `gov` request after that is slower.

### 1.5 Who can verify? (decentralized trust)

Any party can verify a credential your IS issued, for example a **bank**, **without using your IS** and
without registering with it. The bank can keep its own login provider (another IS, Auth0, …). It needs an
**OpenID4VP-capable verifier** plus trust in your issuer:

| The bank configures | Value | Why |
|---|---|---|
| Trusted issuer URL | `https://<domain>/oid4vci` | Must equal the credential's `iss`; anything else is rejected |
| Issuer keys | JWKS `https://<domain>/oauth2/jwks` (or a pasted PEM) | Checks the insurer's signature |
| Presentation definition | type `insurance-policy`, claims e.g. `policy_type`, `valid_until` | What to ask the wallet for |

On a presentation the bank's verifier checks four things:
1. The issuer's signature: the insurer issued the card, and nobody changed it.
2. That `iss` is on its trusted list.
3. Expiry.
4. The wallet's key-binding signature over the **bank's** nonce and audience: Sam's wallet is presenting it
   now, not a copy.

Large ecosystems replace the manual "trusted issuer" entry with **trust lists** (e.g. EU lists of accredited
issuers) or certificate chains.

| | Federation (OIDC) | Verifiable credentials |
|---|---|---|
| The insurer online when Sam proves cover | Required (redirect each time) | Not needed; only the public keys, which are cacheable |
| The bank registered with the insurer | Yes, as an OAuth client | No; it only trusts the issuer's key |
| The insurer learns where Sam used it | Yes, every time | No |
| What Sam shares | Whatever the insurer's token contains | Only the claims the bank asks for (selective disclosure) |

In this demo the clinic view reuses **your** IS as verifier for convenience. A separate **bank verifier** is the
planned extension (see the TODO).

## 2. What WSO2 IS 7.4 gives us

### 2.1 Endpoints

| Purpose | Path | Called by | Auth |
|---|---|---|---|
| Issuer metadata | `/oid4vci/.well-known/openid-credential-issuer` | wallet | public |
| Credential offer | `/oid4vci/credential-offer/{offerId}` | wallet | public |
| Nonce / credential | `/oid4vci/nonce`, `/oid4vci/credential` | wallet | wallet's access token |
| VC template management | `/t/{tenant}/api/server/v1/vc-templates[/{id}[/offer]]` | admin / your backend | management API token (BOA uses admin Basic auth; don't copy that) |
| Start verification | `POST /api/server/v1/openid4vp/vc-verifications` | your backend | M2M token with `internal_vc_verification_create` |
| Read result | `GET /api/server/v1/openid4vp/vc-verifications/{requestId}` | your backend | M2M token with `internal_vc_verification_view` |
| Wallet fetches request | `/openid4vp/v1/request/{requestId}` | wallet | public |
| Wallet posts presentation | `/openid4vp/v1/response` | wallet | public |
| Login QR polling | `/openid4vp/v1/status?requestId=` | `wallet_login.jsp` in the browser | public |
| Signing keys | `/oauth2/jwks` | IS itself, as verifier, for the trusted-issuer check | public |

When the request goes to a sub-organization (`ORG_ID` set), the token endpoint becomes
`/t/carbon.super/o/{orgId}/oauth2/token`, the verification API becomes `/t/carbon.super/o/api/server/v1/openid4vp/…`,
and the scopes become `internal_org_vc_verification_*`. The insurance demo uses the root tenant.

### 2.2 What `is740` already has

The `is740` image, built from `image_builders/is-arm-image-builder/wso2is-7.4.0-SNAPSHOT/`, includes everything
the BOA bundle's IS has:

| Component | Version | Location in pack |
|---|---|---|
| `openid4vc.presentation.{authenticator,common,verification}` | 1.1.9-SNAPSHOT | `repository/components/dropins/` |
| `openid4vc.template.management` | 1.1.9-SNAPSHOT | `repository/components/dropins/` |
| `openid4vc.issuance.{common,credential,offer,metadata}` | 1.1.6 | `repository/components/plugins/` |
| `oid4vci` webapp | n/a | `repository/deployment/server/webapps/oid4vci` |
| `wallet_login.jsp` (login QR page) | n/a | `webapps/authenticationendpoint/` |

**Gap:** the pack's own `deployment.toml` enables OpenID4VP, but the Helm chart doesn't. The chart's
`k8_deployments/kubernetes-is-7.4.0/confs/deployment.toml` overrides the pack file and has no `[openid4vp]`
block. This needs adding **(planned)**:

```toml
[openid4vp]
enabled = true
request_audience = "https://self-issued.me/v2"
```

The `request_audience` value appears as `keyBinding.audience` in the verification result. OID4VCI needs no
toml block; it runs on the plugin defaults.

---

## 3. The Bank of Asgard reference (PR #8)

### 3.1 BOA compared with the insurance customer portal

| | BOA (PR #8) | `insurance-customer-portal` today |
|---|---|---|
| Frontend | React + Vite, `@asgardeo/react`, PKCE public client | Same (`use_cases/insurance/sample_ui_apps/insurance-customer-portal`) |
| IS | 7.4.0-SNAPSHOT, local pack, H2 database | `is740` in k8s, MySQL (copy of 7.3.0) |
| Backend | Express server (`:3002`) that also runs **two verifier apps** (`:3001`, `:3003`) | **None.** A static nginx SPA that calls Platform Gateway APIs |
| Feature gating | SCIM custom attributes (`islinkedtogovwallet`, `isaddressverified`, …) | Token **scopes** only (`user_action`, `ext_privileged*`) |
| How the wallet reaches IS | ngrok host as the IS `[server] hostname` | `is740.demo.choreolabs.com` with a mkcert cert, **reachable only from the Mac** |
| Login | Username/password, plus optional wallet login | Basic or Google, **then TOTP** (InsuranceCustomerPortalApp) |
| Wallet | Lissi 2.11 | Google Doc uses **Heidi** |

`vp-resources` is the earlier, simpler version. Its `verifier-portal/app.js` only verifies, with
`POST /verify` and polling, and has no issuance, no postMessage and no account linking. Its
`asgardeo-react-app` is the stock SDK sample, used in the doc to test **wallet login**.

### 3.2 How BOA works

| Capability | Flow | Code |
|---|---|---|
| **Link my wallet** (OpenID4VP) | The app opens a popup `verifier-portal/verify?reason=wallet-link`. The verifier gets an M2M token, starts a verification with `personal-data-verification`, shows the QR and polls. On `VERIFIED` the popup sends `{holderId}` back to the app with `postMessage`, and the app writes `islinkedtogovwallet=true` and `linkedwalletholders+=holderId` to SCIM. | `app/src/components/wallet-link/wallet-link.jsx`, `app/src/context/wallet-provider.jsx`, `server/verifiers/verifier-portal/app.cjs` |
| **Balance statement** (OpenID4VP) | Same verifier, `reason=statement`. After `VERIFIED` the result page builds a PDF in the browser from the disclosed `given_name`, `family_name` and `iban`. | `verifier-portal/views/result.ejs` |
| **Verify address** (OpenID4VP) | The second verifier (`:3003`, definition `utility-credential-presentation`) reads the disclosed `home_address`. The app writes `homeAddress` and `isaddressverified=true`. | `server/verifiers/vc-verifier-address/` |
| **Issue Bank ID** (OpenID4VCI) | `POST /t/carbon.super/api/server/v1/vc-templates/{ISSUE_TEMPLATE_ID}/offer` returns `offerId`, which becomes `openid-credential-offer://?credential_offer_uri=https://IS/oid4vci/credential-offer/{offerId}` shown as a QR. **IS doesn't signal completion**; the popup assumes success when the user clicks "I've added it". | `app.cjs` `startIssuance` |
| **Login with wallet** | Entirely IS: a Digital Wallet connection on the BOA app's login flow. The user arrives as a **federated** user, so `/scim2/Me` returns 404. BOA works around this with `/me-extended`: it reads the email from `/oauth2/userinfo`, then looks up and patches the SCIM user with admin Basic auth. | `server/server.js` `resolveScimUserByToken` |
| **Feature gating** | "Balance Statement" and "Verify My Address" are disabled until `islinkedtogovwallet === "true"`. "Issue Credentials" isn't gated. | `bank-account-card.jsx` |

Holder ID used for linking: `presentation.holder.id`, which is only set when the wallet binds with a DID.
Otherwise it falls back to the first claim present among `national_id`, `document_number`, `iban` and `email`.
Lissi and Heidi bind with a JWK, so in practice it is the **email**.

### 3.3 BOA configuration, by component

| Component | Config | Key values |
|---|---|---|
| React app | `app/public/config.js` | `ASGARDEO_BASE_URL` (IS), `APP_CLIENT_ID` (SPA), `VERIFIER_PORTAL_URL=:3001`, `VERIFIER_PORTAL_ADDRESS_URL=:3003`; scopes `openid profile email internal_login` |
| Server | `server/.env` | `ASGARDEO_BASE_URL`, `ASGARDEO_TOKEN_ENDPOINT`, `SERVER_APP_CLIENT_ID`/`SECRET` (M2M for user and org management), `SCIM2_ADMIN_USERNAME`/`PASSWORD` |
| Each verifier | `server/verifiers/*/.env` | `IS_BASE_URL`, `CLIENT_ID`/`SECRET` (M2M with VC verification scopes), `DEFINITION_ID`, `ORG_ID`, `APP_PORT`. **Not set, so code defaults are used:** `ISSUE_TEMPLATE_ID` (a hard-coded UUID), `TENANT_DOMAIN`, `ISSUE_ADMIN_*=admin/admin` |
| IS | `deployment.toml` | `[server] hostname=<ngrok>`, `[openid4vp] enabled`, `[cors] allowed_origins` includes `http://localhost:5173` |
| IS Console | n/a | See the list below |

What the BOA IS bundle has configured (from its README and FULL-SETUP-GUIDE, and the scenario author):

| Kind | Items | Notes |
|---|---|---|
| Custom user attributes | `AddressVerified` (`isaddressverified`), `LinkedToGovWallet` (`islinkedtogovwallet`), `LinkedWalletHolders` (`linkedwalletholders`), `IBAN` (`iban`); plus `homeAddress` | The first three are app state, not credential content. `IBAN` and `home_address` go into credentials, so they need the VC dialect workaround (runbook Step 11.2). A template can only use attributes that already exist. |
| Credential templates (3) | `Person Identity Credential` (given_name, family_name, birthdate/email), `Utility Credential` (address claims, e.g. `home_address`; the IS DB shows identifier `utility-template`), `Bank ID` (IBAN) | Person Identity and Utility are loaded into the wallet **before** the demo. Bank ID is issued **during** it. |
| Presentation definitions (2) | `personal-data-verification` (verifier-portal :3001: link wallet, statement), `utility-credential-presentation` (vc-verifier-address :3003: verify address) | Each needs a trusted issuer `https://<host>/oid4vci` + JWKS `https://<host>/oauth2/jwks` |
| Applications | BOA SPA, M2M for the server, M2M for the verifiers (VC verification scopes), a "Lissi Wallet" Digital Wallet application | |
| Connection | Digital Wallet connection (IdP template `digital-wallet`) on the BOA app's login flow | |
| Test user | `jane` / `Jane@1234` | Reset the three state attributes before each run |

### 3.4 Things in BOA not to copy as-is

| BOA does | Problem | Insurance version |
|---|---|---|
| Admin `admin:admin` Basic auth for VC templates and SCIM | The super-admin password sits in a Node server | M2M client-credentials tokens with only the scopes needed |
| `postMessage(…, '*')`, and the listener doesn't check `event.origin` | Any page could fake a "verified" result | Pin the target origin and check `event.origin`. Better: the portal asks the backend for the result instead of trusting the popup. |
| The browser decides "verified" and writes the SCIM claims itself | The client can forge it | The backend reads `VERIFIED` from IS and writes claims server-side |
| Wallet login works even for accounts that never linked a wallet | Noted in BOA's own README | Conditional-auth script: when step 1 is the wallet, require `islinkedtogovwallet=true`, or rely on JIT by design |
| Pending sessions redirect to `/verify-page/:id` | The route doesn't exist | n/a |
| `ISSUE_TEMPLATE_ID` comes from a hard-coded default | Silently points at a template that isn't there on another IS | Look up the template by identifier through the API, and store the result in `credentials.json` |
| Two copy-pasted verifier apps, one per definition | Duplicated code | One service; definition ID passed per request |
| `rejectUnauthorized: false` | n/a | Not needed with ngrok's public certificate, if in-cluster calls go via the public host |
| In-memory session `Map` | Lost on restart | Acceptable for a demo; keep a short time-to-live |

---

## 4. Target design for insurance

### 4.1 Use cases (Google Doc mapped to insurance)

| # | Google Doc use case | Insurance story | Built how |
|---|---|---|---|
| 0 | Issue a Person Identity credential | Sam's government-style ID credential, issued by IS, goes into Heidi | IS config; QR from the offer link |
| 1 | Wallet login | "Sign in with Personal Wallet" on **InsuranceCustomerPortalApp** | IS config only |
| 2 | Wallet login + JIT | A new customer's first wallet login creates their account | One toggle on the connection |
| 3 | Self-registration ("Basic + Wallet") | "Register with Digital Wallet" from the portal's login page | IS Flows config |
| 4 | Standalone verification | e.g. "verify your identity before filing a claim or unlocking premium cover"; "link my wallet" | **verifier service + portal buttons (planned)** |
| (extra) | BOA's Bank ID issuance | Issue an **Insurance Policy Card** credential (policy number, cover type, expiry) | verifier service `/issue` + a template |

### 4.2 Components and how they connect

**Who talks to whom.** Every call to IS, from the phone, the browser or pods, goes through ngrok:

```mermaid
flowchart TB
  subgraph PHONE["📱 Phone"]
    HW["Heidi Wallet"]
  end
  subgraph MAC["💻 Mac browser"]
    CP["Customer portal SPA<br/>insurance-customer.demo.choreolabs.com"]
    CV["Clinic view (planned)"]
  end
  NG(["🌐 ngrok edge<br/>https://&lt;domain&gt;.ngrok-free.dev"])
  subgraph K8S["☸ k8s cluster"]
    subgraph IAM["ns iam"]
      NA["ngrok agent (planned)"]
      IS["WSO2 IS 7.4 (is740)<br/>OIDC · OID4VCI issuer · OpenID4VP verifier<br/>Personal Wallet connection · users"]
    end
    subgraph BAL["ns ballerina"]
      VS["insurance VC verifier service (planned)"]
      BE[("mock insurance backend")]
      AG["insurance agents"]
    end
    PGW["Platform Gateway"]
  end

  HW -- "OID4VCI / OpenID4VP" --> NG
  CP -- "OIDC login" --> NG
  NG --> NA --> IS
  CP -- "issue / verify" --> VS
  CV -- "verify" --> VS
  VS -- "policy" --> BE
  VS -- "M2M: SCIM · offer · vc-verifications" --> NG
  CP -- "APIs + JWT" --> PGW
  PGW --> BE
  PGW --> AG
  PGW -. "JWKS / iss" .-> NG
  AG -. "OBO token" .-> NG
```

**The whole process, end to end** (Sam's journey; the numbers match the table below):

```mermaid
sequenceDiagram
  autonumber
  actor Sam as Sam (Mac browser)
  participant CP as Customer portal SPA
  participant VS as VC verifier service
  participant BE as Insurance backend
  participant IS as WSO2 IS 7.4 (via ngrok)
  participant HW as Heidi Wallet (phone)

  rect rgba(120,160,255,0.12)
  Note over Sam,HW: Before the demo: Person Identity credential (Step 5)
  Sam->>IS: Console: copy person-identity offer URL → QR
  HW->>IS: scan offer · log in as sam@gmail.com (wallet app's own login)
  IS-->>HW: signed SD-JWT (given_name, family_name, email) bound to Heidi's key
  end

  rect rgba(120,220,160,0.12)
  Note over Sam,HW: A. Log in with the wallet (use case 1)
  Sam->>CP: Sign in
  CP->>IS: /oauth2/authorize (PKCE)
  IS-->>Sam: login page → "Personal Wallet" → QR (openid4vp://)
  HW->>IS: GET request_uri · POST presentation (email, names)
  IS->>IS: verify signature (trusted issuer JWKS), key binding, nonce
  IS->>IS: login script: wallet → skip TOTP · assign insu_customer_role if missing
  IS-->>CP: code → tokens (sub = Sam, scope user_action)
  end

  rect rgba(255,200,120,0.15)
  Note over Sam,HW: B. Add Insurance Policy Card (OID4VCI)
  Sam->>CP: "Add policy card to wallet"
  CP->>VS: POST /vc/issue/policy-card (Sam's token)
  VS->>BE: POST /insurance/customer/policy {sam@gmail.com}
  BE-->>VS: POL-HEALTH-009 · HEALTH · 250000 · 2027-01-15
  VS->>IS: SCIM PATCH Sam policy_* (M2M token)
  Note over VS: reuse saved offer link (created once at setup)
  VS-->>CP: openid-credential-offer://…
  CP-->>Sam: QR
  HW->>IS: scan · log in · request credential (+ key proof)
  IS-->>HW: signed Policy Card SD-JWT
  end

  rect rgba(220,140,220,0.12)
  Note over Sam,HW: C. Verify a credential (use case 4, e.g. clinic checks cover)
  CP->>VS: POST /vc/verify {insurance-policy-verification}
  VS->>IS: POST /api/server/v1/openid4vp/vc-verifications (M2M)
  IS-->>VS: requestId, walletUrl
  VS-->>CP: QR (walletUrl)
  HW->>IS: GET request · POST presentation (only requested claims)
  loop every 2 s
    VS->>IS: GET vc-verifications/{requestId}
  end
  IS-->>VS: VERIFIED + disclosed claims
  VS-->>CP: result → unlock feature / show cover
  end
```

How to read it:

| Phase | Steps | Protocol |
|---|---|---|
| **Before the demo** | 1–3: Sam gets a Person Identity credential. He logs in inside the wallet, using the wallet app's own login flow (no TOTP). | OID4VCI |
| **A: Log in with the wallet** | 4–10: the portal redirects to IS, and the login page shows the Personal Wallet QR. Heidi presents directly to IS, and IS verifies it (issuer signature, key binding, nonce). The login script skips TOTP and assigns `insu_customer_role` if missing, then tokens go to the portal. | OIDC + OpenID4VP (use cases 1–3) |
| **B: Add Policy Card** | 11–21: the VC service reads the policy from the backend, writes `policy_*` to Sam in IS, and returns the saved offer link. The portal shows the QR; Heidi logs in and receives the signed card. | OID4VCI |
| **C: Verify** | 22–29: the VC service creates a verification in IS and shows the `walletUrl` QR. Heidi presents only the requested claims to IS, and the service polls until `VERIFIED`. | OpenID4VP standalone (use case 4) |
| **Business APIs** (not drawn) | Unchanged, except Platform GW and the agents now trust `iss = https://<domain>` and fetch JWKS through ngrok. | OAuth2 / JWT |

Key point: **the wallet only ever talks to IS** (steps 2, 7, 20, 26). The portal and the VC service never
handle keys or signatures. They start requests and read results.

### 4.3 Configuration between components

**Hostname change.** IS writes its `[server] hostname` into wallet QR codes, the credential `iss`, the trusted-issuer URL,
**and the `iss` of every OAuth token**. Once `is740` is reachable at the ngrok domain, everything that currently
trusts `https://is740.demo.choreolabs.com` must be repointed. Plan: make the ngrok domain is740's **only** hostname, set
through the existing switch (`switch-identity-provider.sh`) **(planned)**.

| Component | Setting today | Change to | File / place |
|---|---|---|---|
| IS `[server] hostname`, console/myaccount callbacks | `is740.demo.choreolabs.com` (from chart ingress `hostName`) | `<domain>.ngrok-free.dev` | `k8_deployments/kubernetes-is-7.4.0/values.yaml` + `confs/deployment.toml` |
| IS `[openid4vp]` | missing | `enabled = true` | `confs/deployment.toml` |
| IS `[cors] allowed_origins` | n/a | add `https://insurance-customer.demo.choreolabs.com` (and the verifier's origin, if the SPA calls it directly) | `confs/deployment.toml` |
| ngrok agent | n/a | `ngrok http https://wso2is740-identity-server.iam.svc:9443 --url=https://<domain>` | **(planned)** deploy script + Secret from `credentials.json → ngrok.{authtoken,domain}` |
| `credentials.json` | `IdentityServer740.baseUrl=https://is740.demo.choreolabs.com` | `https://<domain>` | `credentials.json` |
| APIM key manager `WSO2IS740` | issuer, token, JWKS URLs on is740.demo.choreolabs.com | ngrok domain | `configure-is-key-manager.sh` |
| Platform GW / AI GW key managers | `WSO2IS740` issuer + JWKS | ngrok domain | `scripts/deployment/platform-gw-min.yaml`, `ai-gw-min.yaml`, 02.2 `mcp-auth` |
| Ballerina agents (OBO token exchange) | token endpoint is740 | ngrok domain | scripts 12, 13 (`Cloud.toml` secrets) |
| Portals | `VITE_IS_BASE_URL` | ngrok domain (rebuild the image) | `06-deploy-sample-ui-apps.sh` |
| Google IdP | redirect `https://is.demo.choreolabs.com/commonauth` | add `https://<domain>/commonauth` in Google Cloud Console | `credentials.json → google.redirectUri` |
| In-cluster DNS | CoreDNS maps `is740.demo.choreolabs.com` to the IS ClusterIP | Either let pods go out through ngrok (simple, public cert), or map the ngrok domain to the ClusterIP (needs an IS cert with that SAN) | `02.1-deploy-is740.sh` |
| Verifier service | n/a | `IS_BASE_URL`, M2M client ID/secret, definition IDs, template IDs | **(planned)** `credentials.json → IdentityServer740.vc.*` |
| Heidi Wallet | n/a | Settings → Connections → Untrusted Issuer/Verifier = **Always Ask** | phone |

> Why not keep `is740.demo.choreolabs.com` for the browser and use ngrok only for the wallet? IS builds the wallet URLs,
> the credential `iss` and token `iss` from one configured hostname. Two hostnames would give tokens and
> credentials an `iss` that doesn't match the URL the other side uses.

ngrok free plan: one static dev domain per account, unchanged across restarts. Browsers get a one-time
"You are about to visit…" warning page. API and wallet calls usually aren't affected. Bandwidth and request
caps are well above demo use.

### 4.4 Verifier service (planned)

The insurance portal is a static SPA, so the M2M secret and the IS calls need a backend. Plan: one small
service, `use_cases/insurance/integration/insurance_vc_verifier/` (Ballerina, consistent with the other
integrations and registered with ICP and Agent Manager through the `icp-integration-registration` skill).
Alternatively, a cleaned-up Node port of BOA's `app.cjs`.

| Route | Does |
|---|---|
| `POST /vc/verify {purpose}` | Maps purpose (`wallet-link`, `claim-identity`, …) to a definition ID, calls `vc-verifications`, returns `{sessionId, walletUrl, qr}` |
| `GET /vc/verify/{sessionId}` | Polls IS. On `VERIFIED` returns the disclosed claims and, for `wallet-link`, writes SCIM attributes server-side for the user in the caller's JWT |
| `POST /vc/issue/policy-card` | Reads the policy from the backend, writes `policy_*` to the user in IS, returns the **saved** offer link (see Step 12) |
| auth | Called from the portal with the user's IS access token (validated, optionally through Platform GW) |

The portal's own changes **(planned)**:
- "Link my wallet" and "Verify identity" buttons that show the QR in a modal (no popup window).
- Gate premium or claim features on `islinkedtogovwallet`, read through the verifier service.

---

## 5a. Automated setup (clean deployment)

Everything in the manual runbook below (§5) is scripted and idempotent. On a fresh cluster, after the base
insurance deployment, in this order:

| # | Command | Does |
|---|---|---|
| 1 | `generic_keystores_secrets/is740/key_gen.sh` | is740 TLS cert (SAN `is740.demo.choreolabs.com` + ngrok domain) |
| 2 | `generic_keystores_secrets/is740/key_gen_ec.sh` | is740 primary keystore: new_keys RSA `wso2carbon` + **EC P-256 `wso2carbon_ec`** (signs OpenID4VP requests, SAN = ngrok domain) |
| 3 | `scripts/deployment/02.2-deploy-is740-ngrok-tunnel.sh` | Public URL for the phone wallet (`credentials.json → ngrok`) |
| 4 | `scripts/deployment/02.1-deploy-is740.sh` | is740 on the public hostname, `[openid4vp]` on, **presentation tables** (`migration/openid4vp-presentation.sql`), CoreDNS zone, truststores, mkcert |
| 5 | `/etc/hosts` (sudo) | `127.0.0.1` line: ngrok domain, `gov-id.demo.choreolabs.com`, `vc-verifier.demo.choreolabs.com`; plus `::1 <ngrok domain>` |
| 6 | `SKIP=setup scripts/wso2_component_configurations/switch-identity-provider.sh is740` | Gateways, APIM key manager, portals and agents trust the new issuer (no IS writes). On a **fresh** is740, run without `SKIP=setup`. |
| 7 | `scripts/wso2_component_configurations/setup-is-verifiable-credentials.sh` | **All IS VC config.** gov: root org, citizens, `citizenship_status`, group `citizen`, template + offer, Heidi app, GovIdPortalApp. carbon.super: presentation definition + gov PEM, Personal Wallet connection, customer-portal login + TOTP-skip script, `citizen` → `insu_customer_role`, Verifier Portal M2M, Heidi app. |
| 8 | `use_cases/sample_ui_apps/gov-id-portal/deploy.sh` | `https://gov-id.demo.choreolabs.com` |
| 9 | `use_cases/sample_ui_apps/verifier-portal/deploy.sh` | `https://vc-verifier.demo.choreolabs.com` |

**Troubleshooting (also hits `setup-is-verifiable-credentials.sh` C4 only if run without admin): 403 `APP-60520` ("Operation is not permitted") when `setup-is-identity-resources.sh` updates
`InsuranceCustomerPortalApp`.** That app's login flow carries an adaptive script (skip TOTP after a wallet
login). Changing a login script needs the scope `internal_application_script_update`, which is NOT in the
Application Management API: it belongs to the system API **Application Authentication Script Management API**
(`/api/server/v1/applications/(.*)/authenticationSequence/script`). Since 2026-11-19 the script's Phase 0
authorizes `fullflowManagementApp` for it automatically (with admin:admin). If you still see the 403 (e.g. an
older copy of the script), grant it by hand, then re-run the setup script — no secret regeneration needed:
1. IS Console (`https://<ngrok domain>/console`, as `admin`) → **Applications** → **fullflowManagementApp** →
   **API Authorization** → **+ Authorize an API Resource**.
2. API Resource: **Application Authentication Script Management API**; tick **Update Application Authentication
   Script** (and any other scope listed); policy **Role Based**; **Finish**.
3. Check: a `client_credentials` token for the app requested with
   `scope=internal_application_script_update` returns that scope.
Or with the REST API as admin: `POST /api/server/v1/applications/<mgmt app id>/authorized-apis` with
`{"id":"<that API resource id>","policyIdentifier":"RBAC","scopes":["internal_application_script_update"]}`
(find the id with `GET /api/server/v1/api-resources?limit=500`; the `identifier eq` filter does not match
identifiers containing `(.*)`).


Citizens in `gov`: `sam@gmail.com`, `jane@gmail.com`, `mark.taylor@example.com`. Their password is `demoUsers.password` (credentials.json);
`citizenship_status=citizen`. Wallet-created insurer accounts (Jane, Mark) need **admin activation**: in `carbon.super`, add
them to group `citizen` (Step 9 note). The clean-cluster runbook has the same as **Phase P**
(`use_cases/insurance/CLEAN_CLUSTER_DEPLOYMENT.md`).

## 5. Build it yourself: step-by-step runbook

Each step says **what** to do and **why**. Steps tagged **[Claude]** are scripted or repo changes; ask
Claude Code to run them ("run step 2"). Steps tagged **[Console]** are done in the IS Console. Steps tagged
**[Doc §…]** link to the section of the
[Google Doc](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0)
whose screenshots have the exact form values. Open the link and follow the numbered instruction quoted here.

Throughout, `<domain>` means your ngrok dev domain, e.g. `xxxx.ngrok-free.dev`.

**Order matters.** The public hostname must be final before you issue any credential. The hostname is
written into the credential's `iss` and into the trusted-issuer setting, so changing it later means
re-issuing every credential and editing every presentation definition.

```
Step 0  (optional) learn on the BOA bundle on your Mac
Step 1  ngrok account + domain                   ← get IS a public URL
Step 2  run ngrok for is740                      [Claude]
Step 3  switch is740 to the public hostname      [Claude]  + turn on OpenID4VP
Step 4  Heidi Wallet on the phone
Step 5  issue Person Identity credential         (OID4VCI)
Step 6  presentation definition + trusted issuer
Step 7  Use case 4: standalone verification      ← first end-to-end OpenID4VP test
Step 8  Use case 1: wallet login
Step 9  Use case 2: JIT provisioning
Step 10 Use case 3: self-registration
Step 11 Insurance Policy Card credential (custom attributes)
Step 12 Insurance portal integration             [Claude]
Step 13 Reset + demo run
```

### Step 0 (optional): learn on the BOA bundle first

**What:** run `~/Downloads/BOA-VC-Demo` exactly as its `FULL-SETUP-GUIDE.md` says, on your Mac.
**Why:** everything there is already configured, so you see every flow working in about an hour before
building it yourself. It doesn't touch the cluster.
**Note:** a free ngrok account has **one** domain. Run either this bundle or the cluster's ngrok (Step 2),
not both at the same time.

### Step 1: ngrok account, authtoken and domain

**What:** create the public HTTPS address the phone will use to reach IS.
**Why:** the wallet runs on your phone and must reach IS for every operation: fetching the offer, logging in,
fetching the presentation request and posting the presentation. `is740.demo.choreolabs.com` only exists on your Mac
(`/etc/hosts` and a mkcert cert). ngrok gives a public name with a real, publicly trusted certificate.

1. Go to <https://dashboard.ngrok.com/signup> and sign up (Google or GitHub login works). Verify your email
   if asked. The free plan is enough.
2. **Authtoken:** in the dashboard's left menu go to **Getting Started → Your Authtoken** (also under
   **Identity & Access → Authtokens**). Click **Copy**. Treat it like a password.
3. **Domain:** in the left menu go to **Universal Gateway → Domains** (called **Domains** in older layouts).
   Free accounts get one dev domain assigned automatically, `something-random.ngrok-free.dev`. If the list is
   empty, click **+ New Domain** to claim the free one. It never changes as long as the account exists.
4. Add both to `credentials.json`, which is gitignored, so you don't paste the token into chat:
   ```json
   "ngrok": { "authtoken": "<token>", "domain": "something-random.ngrok-free.dev" }
   ```

Free-plan limits: one domain, a one-time browser warning page, and monthly bandwidth and request caps. After
Step 3 **all** IS traffic for the demo goes through ngrok. That includes token calls from the agents and
gateways, not only the wallet. Keep an eye on usage in the dashboard.

### Step 2 [Claude]: run ngrok for is740 inside the cluster

**What:** a small `ngrok/ngrok` Deployment in namespace `iam`. It forwards `https://<domain>` to the
`wso2is740-identity-server:9443` Service. The authtoken and domain come from a k8s Secret built from
`credentials.json`.
**Why in the cluster, not on the Mac:** it starts and stops with IS, survives colima restarts, and you don't
have to remember to run it before a demo. It's the same pattern as the travel demo's cloudflared sidecar.
**Check:** from your phone on mobile data (not Wi-Fi), open
`https://<domain>/oid4vci/.well-known/openid-credential-issuer`. You should get JSON. Until Step 3 its URLs
still say `is740.demo.choreolabs.com`, which is expected.

### Step 3: switch is740 to the public hostname (option B: one name, local routes)

**Goal:** IS's one and only name becomes `<ngrok.domain>`, so every wallet link, credential `iss` and token `iss` uses
it. Each party reaches IS by its shortest route:

| Who | Route |
|---|---|
| Heidi Wallet + its in-app login (phone) | internet → ngrok edge → `ngrok-is740` pod → IS (Step 2) |
| Mac browser (portals, Console) | `/etc/hosts` 127.0.0.1 → local ingress (mkcert certificate) → IS |
| Pods (gateways, agents, APIM) | CoreDNS → IS Service ClusterIP (is740 TLS certificate) |

Based on the official IS guide "Change the hostname"
(`/Users/ramindu/wso2/libs/rfp-tool/docs/is/en/includes/deploy/change-the-hostname.md`).
**IS itself is never configured through APIs here** (your rule). The only IS changes are the
`deployment.toml` (chart) and the Console steps marked **[You]**.

What a read-only database check found (2026-10-04): `02.1` rewrote `is.demo.choreolabs.com` → `is740.demo.choreolabs.com` inside the
copied database. Here is what each place means:

| Where (DB) | Value | Action |
|---|---|---|
| Google connection `callbackUrl` | `https://is740.demo.choreolabs.com/commonauth` | **[You] 3.7a**: it breaks Google login otherwise |
| B2B apps' back-channel logout URL (InsuranceB2BPortalApp, InsuranceB2BProvisioner) | `https://is740.demo.choreolabs.com/identity/oidc/slo` | **[You] 3.7b**, optional |
| Resident IdP OIDC entity ID (root + 2 B2B orgs) | `https://is740.demo.choreolabs.com:443/oauth2/token` | Leave. Token `iss` is built from `[server] hostname` (`[oauth.oidc] id_token.issuer`); the entity ID is used only if `id_token.use_entityid_as_issuer = true`. Proof: discovery says `…/oauth2/token` with **no** `:443`. |
| SAML / WS-Federation entity IDs, home realm ID | `is740.demo.choreolabs.com…` | Leave (not used by the demo) |
| SCIM `meta.location` (10 users, 5 groups), registry `host-name`, 2 old auth codes | `is740.demo.choreolabs.com…` | Leave (just links; codes expire) |

**3.1 [Claude] IS TLS certificate with the new name.** Regenerate `generic_keystores_secrets/is740`
(`key_gen.sh`) with SAN = `<ngrok.domain>` **plus** the existing `is740.demo.choreolabs.com` and Service names.
**Why:** pods will call `https://<ngrok.domain>` straight at the IS Service, so the certificate IS serves must contain
that name. This is the TLS-only keystore, which the guide calls a separate keystore for Tomcat. Token-signing
keys (`wso2carbon.p12`) are **not** touched, so existing tokens, JWKS and encrypted data stay valid.

**3.2 [Claude] Chart changes** (`k8_deployments/kubernetes-is-7.4.0`):
- `values.yaml` `deployment.ingress.hostName: "<ngrok.domain>"`. This is the single input for `[server] hostname`, the
  ingress host rule and the self-registration callback. The Console/My Account callbacks and the Console's
  `serverOrigin` follow it automatically (templated at pod start). `proxyPort = 443` is already set, so URLs
  have no `:9443`.
- `confs/deployment.toml`: add `[openid4vp] enabled = true` and `request_audience = "https://self-issued.me/v2"`.
  These were missing; the presentation side was off.

**3.3 [Claude] Redeploy is740** with `02.1-deploy-is740.sh`. It takes the host from `values.yaml` and doesn't
re-copy the database. It applies the new TLS keystore, runs the helm upgrade, adds the CoreDNS entry for `<ngrok.domain>`
(keeping `is740.demo.choreolabs.com` during the move), and imports the new certificate into APIM's and IS's truststores.
**DNS gotcha (found 2026-10-04):** `coredns-custom`'s zone block only serves the **`demo.choreolabs.com` zone**, so a
`*.ngrok-free.dev` entry there is ignored and pods resolve the public ngrok IP. `02.1` therefore writes a separate
one-name zone block, `is740-public.server`, with no fallthrough, so AAAA queries don't leak to ngrok either.
Check from a pod: `curl -sk -w '%{remote_ip}' https://<domain>/oauth2/jwks` must show the IS ClusterIP.
**Downtime:** about 5 min; all logins are down meanwhile.

**3.4 [Claude] Browser trust:** step 15 (mkcert) issues the ingress certificate (`iam/is740-tls`) for `<ngrok.domain>`.

**3.5 [You] `/etc/hosts`:** add the name to the existing `127.0.0.1` line:
```bash
sudo sed -i '' 's/^127\.0\.0\.1\tis740\.demo\.choreolabs\.com /127.0.0.1\t<ngrok.domain> is740.demo.choreolabs.com /' /etc/hosts
grep <ngrok.domain> /etc/hosts
```
Also override **IPv6**. The ngrok name exists in public DNS with IPv6 (AAAA) records, and `/etc/hosts` with
only an IPv4 line doesn't hide them, so a browser may still go out through ngrok:
```bash
echo -e "::1\t<ngrok.domain>" | sudo tee -a /etc/hosts
sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder
```
Nothing listens on `[::1]:443`, so the IPv6 attempt fails instantly and the browser uses 127.0.0.1. `*.demo.choreolabs.com`
names don't need this, because they don't exist in public DNS.
From now on the Mac **doesn't** use ngrok for this name. Test the public route from the phone only.

**3.6 [You] Check IS on its new name** (Mac browser):
- `https://<ngrok.domain>/oauth2/token/.well-known/openid-configuration`: `issuer` must be `https://<ngrok.domain>/oauth2/token`.
- `https://<ngrok.domain>/oid4vci/.well-known/openid-credential-issuer`: `credential_issuer` must be `https://<ngrok.domain>/oid4vci`.
- `https://<ngrok.domain>/console`: log in as admin. A padlock with no warning means the mkcert certificate works.

**3.7 [You] Console leftovers:**
- **a. Google login.** **Console → Connections → Google**. In the settings, the callback / authorized redirect
  URL must read `https://<ngrok.domain>/commonauth`. If the field is editable and shows the old host, change it and
  **Update**. Then in **Google Cloud Console → APIs & Services → Credentials → (the OAuth client) →
  Authorized redirect URIs**, add `https://<ngrok.domain>/commonauth` and **Save**.
  **Why:** Google sends the user back to this exact URL. A mismatch gives `redirect_uri_mismatch`.
  **Gotcha (2026-10-04):** the IS 7 Console shows this field **read-only**, and the value stored in the database
  (copied from 7.3.0 by `02.1`) stays `https://is740.demo.choreolabs.com/commonauth`. Google then happily redirects to the old
  host, because both URIs are registered there. Fix it with the IdP API: `PUT
  /api/server/v1/identity-providers/{google-idp-id}/federated-authenticators/R29vZ2xlT0lEQ0F1dGhlbnRpY2F0b3I` with all
  four properties (`ClientId`, `ClientSecret` from `credentials.json → google`, `callbackUrl` with the new host,
  `AdditionalQueryParameters=scope=email openid profile`). Done this way, on request, on 2026-10-04.
- **b. (Optional) B2B apps.** **Console → Applications → InsuranceB2BPortalApp → Protocol → Back-channel
  logout URL**: set the host to `<ngrok.domain>`, then **Update**. Do the same for **InsuranceB2BProvisioner**. These are
  leftovers from the copy; nothing in the demo uses them.

**3.8 [Claude] Repoint the demo at the new issuer, without writing to IS.**
- Set `credentials.json → IdentityServer740.baseUrl = https://<ngrok.domain>`.
- Replace the hard-coded `is740.demo.choreolabs.com` with that value in: `scripts/lib/idp.sh` (default),
  `configure-is-key-manager.sh`, `platform-gw-min.yaml` / `ai-gw-min.yaml` (gateway key manager issuer + JWKS),
  `02.2-deploy-mcp-and-llm-proxies-in-ai-gw.sh` (`mcp-auth`), `use_cases/b2busecase/config.js`,
  `switch-identity-provider.sh` (reachability check) and step 15's host list.
- Add a `SKIP=setup` option to `switch-identity-provider.sh`, so the switch **never runs**
  `setup-is-identity-resources.sh`, which writes to IS. The scripts that remain only **read** from IS.

**3.9 [Claude] Run the switch:** `SKIP=setup ./switch-identity-provider.sh is740`, then re-apply the Platform and
AI Gateway configs. In order:
- AI Workspace
- API Portal
- APIM key manager `WSO2IS740` (new issuer, token and JWKS URLs)
- portal images rebuilt with `VITE_IS_BASE_URL=https://<ngrok.domain>`
- B2B app
- agents 12/13 (token endpoint)
- TLS

About 20–30 min.

**Order gotchas (hit 2026-10-04):**
- Re-apply the gateways **after** the switch, then run **step 15 again**, then `fix-platform-gw-after-restart.sh`.
  The Platform Gateway's helm upgrade re-creates its cert-manager `Certificate`, which overwrites the mkcert
  certificate on `platform.gw.demo.choreolabs.com:8443`. The browser then shows a certificate error on the portal's API
  calls.
- `05.1` and `13` prompt even when the tokens are saved. Run them non-interactively with
  `printf '\n\ny\n' | …` (reuse the token, reuse the Moesif key, then Proceed).
- `13` used to fetch its Platform API token from Asgardeo even on IS. It now uses the active IdP.

**3.10 [You] Smoke test:**
1. **Customer portal:** log in as Sam (password, then TOTP) and check policies load.
2. **Agent chat:** the OBO consent popup opens on the new host.
3. **Employee portal:** log in as manager.
4. **Google login** on the customer portal.
5. **API Portal and AI Workspace** login.
6. **Phone:** `https://<ngrok.domain>/oid4vci/.well-known/openid-credential-issuer` now shows `<ngrok.domain>` (check that the ngrok
   warning page doesn't block it).

**Rollback:**
1. Set `hostName` back to `is740.demo.choreolabs.com` and re-run `02.1`.
2. Restore `IdentityServer740.baseUrl`; the switch backs up `credentials.json` in `~/k8s-backups`.
3. Re-run `SKIP=setup ./switch-identity-provider.sh is740`.

### Step 4: Heidi Wallet on the phone

**What:** install **Heidi Wallet**, then **Settings → Connections → Untrusted Issuer/Verifier → Always Ask**.
**[Doc §]** [Prerequisites → 1. Heidi Wallet](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.56wfhaug7ifs)
**Why:** wallets keep lists of trusted issuers and verifiers. A demo IS isn't on them, so Heidi would refuse.
"Always Ask" makes it prompt you instead.

### Step 5: issue a Person Identity credential (OpenID4VCI)

The demo users already have first name, last name and email (e.g. `sam@gmail.com` → Sam Customer), so the
credential has real values.

**5.1 [Console] Credential template.**
Go to **Verifiable Credentials → + New Credential Template**:
- identifier `person-identity`
- display name `Person Identity Credential`
- format SD-JWT VC (`dc+sd-jwt`)
- attributes `given_name`, `family_name`, `email`

**Why:** the template is the recipe for the credential. The identifier becomes the OAuth `scope` the wallet
requests, and the `vct` (credential type) that presentation definitions ask for. The doc's demo pack ships
this template pre-made; your is740 doesn't, so you create it. These are all standard attributes, so the
custom-attribute workaround (Step 11.2) isn't needed.

**5.2 [Claude] Heidi's wallet application.**
- **What:** create a "Digital Wallet Application" with client ID `c3ce7a6c-2bbb-4abe-909c-41bc9463d3c5` and
  redirect `ch.ubique.funke://issuance` through the Application Management API.
- **Why:** in OpenID4VCI the wallet is an OAuth client. Heidi always uses that fixed client ID, and the Console
  can't set a custom client ID, so it must be created through the API.

**5.3 [Console] Allow Heidi to request this credential.**
Open the new app, go to **Authorize → Authorize Verifiable Credential**, choose `person-identity` and
**No Authorization Policy**, then **Finish**.
**Why:** without this, IS refuses the wallet's `scope=person-identity` request.

**5.4 Issue it.** **[Doc §]** [4. Issuing a Verifiable Credential](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.rxft328zxszm)
- Do bullets 3–8: open the template's **Offer** tab and copy the Offer URL, make a QR code, scan it with
  Heidi, then sign in.
- Sign in as **`sam@gmail.com`**, not `jane`. The sign-in happens in the Heidi app's own login flow (plain
  username and password by default), so the customer portal's TOTP doesn't apply here.
- For the QR, instead of qrfy.com you can run `brew install qrencode`, then
  `qrencode -t ANSIUTF8 '<offer url>'`. That prints the QR in the terminal.

**Why:** this is the authorization-code issuance flow from §1.3. The credential is built from Sam's profile
and bound to a key that only Heidi on this phone holds.

**Check:** in Heidi, open the credential's details. `iss` must be `https://<domain>/oid4vci`.

### Step 6: presentation definition and trusted issuer

**What and why:** the presentation definition is the verifier's request ("an SD-JWT `person-identity` with
email, given_name and family_name"). The trusted issuer tells IS whose signature to accept, which is the
core of the trust model.

**[Doc §]** [Creating a Presentation Definition](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.4j57y8248d6r):
- Do **"3. Enter the following details."** using the screenshot. Use identifier `personal-data-verification`;
  BOA and the verifier portals use exactly this name.
- Do **"4. Click Create."** and **"5. Open the Personal Data Verification presentation definition and
  select the Attributes tab."**
- Do **"6. Click Add Attribute and add the email attribute as shown below."** Then repeat for
  `family_name` and `given_name`, and **Save**.

In the same section, scroll down to **"Configuring Trusted Issuers"**:
- Steps 1–2 check the `iss` in Heidi (you did this in Step 5.4).
- Step 3: open the **Trusted Issuers** tab, then **Add Trusted Issuer**.
- Step 4: choose method **JWKS Endpoint**, then use the screenshot with **your** values: Issuer URL
  `https://<domain>/oid4vci`, JWKS URI `https://<domain>/oauth2/jwks`. Then **Add**.

> **On this setup use PEM, not JWKS (found 2026-10-05).** With a JWKS URI, IS fetches the issuer keys at verification time,
> and its hard-coded **SSRF protection** (`HttpClientUtil`: rejects loopback, link-local, site-local and any-local addresses)
> blocks the fetch, because inside the cluster the public name resolves to IS's **private** ClusterIP (split-horizon DNS,
> Step 3). The result: Heidi "error occurred while verifying credential", IS `VPV-60006 SSRF Validation Failed: Target resolves
> to an internal or restricted IP address` (DEBUG only), audit `VP-Verification-Failed` / `invalid_credential`. Fix: trust
> method **PEM certificate**, the issuer's RSA signing certificate (`generic_keystores_secrets/is740/vc-issuer-signing-cert.pem`,
> alias `wso2carbon`, same key as the RSA entry in `/oauth2/jwks`, **valid to 2027-09-01**). There's no fetch, so no SSRF
> check; the key is **pinned**, so re-paste it if the issuer's key rotates. A real issuer with a public JWKS passes the check.
> Debugging tip: add logger `org.wso2.carbon.identity.openid4vc` = DEBUG to `log4j2.properties` in the IS pod (hot-reloads),
> then revert.

### Step 7: Use case 4, standalone verification (first OpenID4VP test)

> **Deployed version (2026-10-05):** the vp-resources verifier portal also runs in k8s at **`https://vc-verifier.demo.choreolabs.com`**
> (`use_cases/sample_ui_apps/verifier-portal/deploy.sh`; M2M creds in `credentials.json → IdentityServer740.applications.VerifierPortal`,
> `DEFINITION_ID=… ./deploy.sh` to change the definition). Two infrastructure gaps had to be fixed for any OpenID4VP flow on this
> MySQL/7.3.0-copied is740:
> 1. Missing presentation tables (`migration/openid4vp-presentation.sql`, see Step 6).
> 2. **No EC signing key.** IS signs each wallet request (`typ oauth-authz-req+jwt`, **ES256**, `x5c`) with the tenant EC key
>    `wso2carbon_ec` and sets `client_id = x509_san_dns:<SAN of that cert>`. Fixed with is740's own primary keystore
>    (`generic_keystores_secrets/is740/key_gen_ec.sh`, SAN = public hostname). The `response_uri` host matches the SAN, as the spec requires.
>
> A decoded request (what Heidi downloads from `request_uri`): `response_type=vp_token`, `response_mode=direct_post.jwt`
> (the wallet **encrypts** its answer), `aud=https://self-issued.me/v2`, a one-time `nonce`, and a **DCQL** query:
> `{credentials:[{id:"person-identity", format:"dc+sd-jwt", meta:{vct_values:["person-identity"]}, claims:[given_name, family_name, email]}]}`.

**Why this use case first:** it tests issuance, the presentation definition and trusted issuer, and IS's
verification on their own, without touching any login flow. If this works, every later failure is about
login configuration, not about credentials.

1. **[Doc §]** [Create a Machine-to-Machine Application](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.840c302k9dkn):
   follow all steps. The app is named "Verifier Portal", with **VC Verification API** scopes
   `internal_vc_verification_create` and `internal_vc_verification_view`.
   **Why:** the verifier backend calls IS's verification API as itself (client credentials), not as a user.
2. **[Doc §]** [Configure the Verifier Portal Application](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.vhy3fme5xh1h):
   edit `~/Downloads/vp-resources/verifier-portal/.env` with `CLIENT_ID`, `CLIENT_SECRET`,
   `IS_BASE_URL=https://<domain>`, `ORG_ID=` (blank) and `DEFINITION_ID=personal-data-verification`.
3. **[Doc §]** [Start the Verifier Portal](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.wpuobka3lflq):
   in `verifier-portal`, run `npm install && npm start`, then open <http://localhost:3001>.
4. **[Doc §]** [Verify a Credential](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.t6git4nz2zjb):
   Generate Verification Request, scan with Heidi, then SHARE INFOS. Compare the result with
   [Understanding the Verification Result](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.cpir8r9ciqrc).
   Look for `status: VERIFIED`, the three claims, `holderBinding` and `keyBinding.verified: true`.

### Step 8: Use case 1, log in with the wallet

**What and why:** a **Digital Wallet connection** is an identity provider whose "login" is a verified
presentation. IS matches the presented `email` to an existing user and signs them in. No password is needed.

1. **[Doc §]** [Create a Digital Wallet Connection](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.nuyauyar3w9m):
   do steps 1–3, then **"4. Enter the following details."** using the screenshot. Name it `Personal Wallet` and
   pick `personal-data-verification`. Then **Create**.
2. **[Doc §]** [Configure Attribute Mapping](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.z6ujjh81s819):
   do **"3. Add the following mappings:"** using the screenshot: `email` → `http://wso2.org/claims/emailaddress`,
   plus given_name and family_name. Then **Save**.
   **Why:** this turns credential claim names into IS user attributes.
3. **[Doc §]** [Configure the Subject Attribute](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.rewqo2ies48):
   set the subject attribute to `email`, then **Update**.
   **Why:** without it IS uses `sub` or `cnf` (the wallet key), which matches no account.
4. **Test on a clean app first.** Follow [Configure the Demo Application](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.4p0sa41q8rxd)
   (a new SPA plus `asgardeo-react-app/src/config.json` with `baseUrl: https://<domain>`),
   [Configure the Scopes](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.afc5c2ky3k6m),
   [Configure the Login Flow](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.skjz9dewxnbm),
   [Start the Application](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.bl6s0bwbw0by) and
   [Test the Wallet Authentication Flow](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.nsgg4pfloly5).
   **Why:** this app has no TOTP, Google or conditional script, so it isolates the wallet login.
5. **Then the insurance portal.** In **InsuranceCustomerPortalApp → Login Flow**, add **Personal Wallet** as a
   step-1 option next to Username & Password and Google.
   **TOTP (done 2026-10-04):** a conditional-auth script on InsuranceCustomerPortalApp runs TOTP (step 2)
   only after password or Google, not after a login through the `Personal Wallet` connection. A wallet
   presentation is already two factors: the device-bound key (something you have) and the wallet's PIN or
   biometric unlock (something you know or are). The script is managed by `setup-is-identity-resources.sh`
   (Phase 2c + `authScript`) and is already applied live. Re-running that script also finds a
   `Personal Wallet` connection and keeps it as a step-1 option, so it doesn't drop the option you add
   here. **The connection must be named exactly `Personal Wallet`.**

> **Step 8 gotchas (2026-10-05, now working):**
> 1. The connection template's default name is `Digital Wallet`. Rename it to **`Personal Wallet`**, or the portal's login
>    script runs TOTP after the wallet, TOTP fails for the wallet user, and the browser silently lands back on the portal's
>    signed-out page with only `?state=` (audit: Step 2 totp, Failure).
> 2. **Subject attribute `email` alone does NOT log in as the existing local account** in this build. IS logs
>    "Subject claim could not be found… Defaulting to Name Identifier", the user is a **federated** wallet user with no
>    groups or roles, so there's no `user_action` and the Platform Gateway returns **401**. Fix: Personal Wallet → **Just-in-Time
>    Provisioning**: enabled, provision silently, PRIMARY, **associate local user**, lookup `email` → Username
>    (same as the Google connection). An existing user is logged in **as** the local account; an unknown user is **created**,
>    which is Step 9. The login script then assigns `insu_customer_role` if it's missing.

### Step 9: Use case 2, JIT provisioning

**What and why:** when a wallet login's email doesn't match any user, IS **creates** the user from the
credential's claims.

**Use a throwaway user, not Sam.** The doc deletes Jane. Deleting `sam@gmail.com` would break the rest of
the insurance demo: TOTP, policies keyed by email, the OBO consents.
1. **[Claude]** or **[Console]**: create a user `jane@gmail.com` (given name Jane, family name Doe).
   The mock backend already has her policy (`POL-HEALTH-014`). Issue her a Person Identity credential (Step 5.4, signing in as Jane). Heidi can hold both
   Sam's and Jane's credentials.
2. Delete Jane in **User Management → Users**.
3. **[Doc §]** [Enable JIT Provisioning](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.2c0fctv39w8q),
   then [Test JIT Provisioning](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.hnj69vlp9g8a)
   using the clean demo app from Step 8.4. When Heidi asks, pick **Jane's** credential.

**Customer role, automatic (done 2026-10-04):** JIT and self-registration don't assign groups. Without
`insu_customer_role` the user has no `user_action` scope, and the portal's API calls are rejected. The
InsuranceCustomerPortalApp login script handles this: on a **wallet** login, if the user doesn't have
`insu_customer_role`, it calls `assignUserRolesV2(context, ['insu_customer_role'])`. Only wallet logins do
this, so an employee signing in to the customer portal with a password never gets the customer role.

Why not the other options:
- **Change the `selfsignup` role.** It is an *organization*-audience role. On is740 it doesn't even exist
  until the first self-registration. InsuranceCustomerPortalApp only uses its own *application*-audience
  roles, so permissions added to `selfsignup` wouldn't reach its tokens.
- **The registration flow's external-service extension.** It can only replace user attributes and the
  password, not roles or groups.

**Check after the first JIT wallet login:** if the first portal session still lacks `user_action`, log out
and back in. The role is in place from the second login.

> **Known limitation (corrected 2026-10-06): wallet-provisioned users get NO customer role on this build.** Verified
> through the audit log over several logins. JIT creates the account, but nothing assigns `insu_customer_role`, on the
> first login or any later one. The earlier "sign out and in once" observation was most likely the **other** card (Sam's)
> being picked in Heidi, since both cards look identical. Things tried and ruled out:
> - the login script's `assignUserRolesV2`: it acts on the federated wallet subject, not the local account (no role event);
> - connection groups / external groups on the role: no Groups support on Digital Wallet connections;
> - a connection group claim: it makes JIT re-sync and wipe roles;
> - provisioning-attribute defaults (product team's suggestion): `provisioningClaims` are silently not stored for the
>   Digital Wallet connection, for any claim, even with `[authentication.endpoint] enable_merging_custom_claim_mappings_with_default`.
>
> JIT **attribute sync** must be **Preserve local** (`PRESERVE_LOCAL`); `OVERRIDE_ALL` deletes the `roles` value at every
> login. Working options:
> - **(a) admin activation:** add the user to group `citizen` in carbon.super after their first wallet login (it carries the pack's customer role, `usecase.json vc.holderGroupRole`);
> - **(b) a Pre-Issue Access Token action** that adds `user_action` for Personal Wallet logins.

### Step 10: Use case 3, self-registration with the wallet

**What and why:** the registration flow gets a "Digital Wallet" step, and the verified claims fill in the
new account. The user doesn't type anything.

**Impact:** the registration flow is tenant-wide, so it applies to the **Register / Create account** link on
every app's login page in `carbon.super`. **Existing users aren't affected.** They keep logging in as before,
and registration only runs when someone clicks Register. Self-registered users get **no groups or roles**, so
in the insurance portal they have no `user_action` scope and no policies in the backend. That's fine for
showing registration with the clean demo app; making them full insurance customers would need a role
assignment step in the flow.

Use **Mark Taylor**, `mark.taylor@example.com`; the backend has his policy, `POL-HEALTH-015`. He isn't Mark
Manager (`manager@insu.demo.choreolabs.com`). As with Jane, create him, issue him a Person Identity credential, then delete
him, so the wallet holds a credential for an email that has no account. Then follow, in order:
- [Enable Flows](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.r0njez39jf8k)
- [Select a Registration Template](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.2zxf6vjxtg67): **Basic + Wallet**
- [Configure the Digital Wallet Step](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.g5tyu3mxf5m7): connection **Personal Wallet**, then **Publish**
- [Enable Auto Login After Registration](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.z5w17q49v4m8) (optional)
- [Test Self-Registration](https://docs.google.com/document/d/1f47Yk_CgwFFZSV_6SZOOLDEZZskuBLKkk6Buijfg9NM/edit?tab=t.0#heading=h.7md0vht1mpl8)

### Step 11: Insurance Policy Card credential (the insurance-specific part)

**What:** a second credential that IS issues: proof of cover, like a digital insurance card. Sam can show it
to a third party, such as a hospital or clinic, which verifies it **without calling the insurer**. Sam's policy
in the mock backend is **health** cover (`POL-HEALTH-009`, Enhanced, $250,000), so the story is a clinic
checking cover before treatment. Each customer has exactly one policy (`mock_insurance_backend/data_mappings.bal`),
so one set of profile attributes per user is enough. Sam's `endDate` is `2025-01-15`; move it into the future
first, or the card shows as expired.

**11.1 [Console] or [Claude] Custom attributes.**
Create `policy_number`, `policy_type`, `coverage` and `valid_until` under **Attributes**.
**Why:** templates can only use attributes that already exist on the user. IS issues credentials only from
the user's profile.

Where the values come from:
- **First iteration:** set Sam's values by hand, copied from the backend.
- **Target:** the backend owns policy data, and IS only signs it. When the customer clicks "Add policy card to
  wallet", the verifier service (Step 12) does three things in order:
  1. Reads the policy from the backend for the logged-in user's email.
  2. Writes the four attributes to the user with a SCIM PATCH.
  3. Returns the template's saved offer link (no new offer per click).

  The data is current at issuance time, with no background sync job.
- **Limitation:** a credential is a signed snapshot. If the policy is cancelled later, the card in the wallet
  still says ACTIVE until it expires. Keep the credential lifetime short. Ask the scenario author whether
  IS 7.4 supports credential revocation (status lists).

**11.2 [Console] + curl. Make each custom attribute usable in credentials** (IS 7.4.0-SNAPSHOT workaround,
from the scenario author).
- Credential claim names come from a separate claim dialect, `http://wso2.org/vc/claim` (dialect id
  `aHR0cDovL3dzbzIub3JnL3ZjL2NsYWlt`). Its 31 built-in entries use **short** names, e.g.
  `given_name → http://wso2.org/claims/givenname`.
- The Console bug: **Attributes → Verifiable Credentials → Add Attribute** saves a custom attribute under a
  **full URL** (`http://wso2.org/vc/claim/policy_number`). The credential then carries that URL as the claim
  name, and presentations that ask for `policy_number` don't match. This should be fixed by 7.4 GA.

For each attribute:
1. If you already added it under **Verifiable Credentials** in the Console, remove that VC entry (not the
   custom attribute itself).
2. Add it with a short name:
   ```bash
   curl -sk -u admin:<pwd> -X POST \
     'https://<domain>/api/server/v1/claim-dialects/aHR0cDovL3dzbzIub3JnL3ZjL2NsYWlt/claims' \
     -H 'Content-Type: application/json' \
     -d '{"claimURI":"policy_number","mappedLocalClaimURI":"http://wso2.org/claims/policy_number"}'
   ```
   The Console sends `"claimURI":"http://wso2.org/vc/claim/policy_number"`. That is the bug.
3. Check: a `GET` on the same URL lists `policy_number -> http://wso2.org/claims/policy_number`.

**11.3 [Console] Template, authorization and issuance.**
- Create the template: identifier `insurance-policy`, display name `Insurance Policy Card`, attributes
  `given_name`, `family_name`, `policy_number`, `policy_type`, `coverage`, `valid_until`.
- Authorize it on the Heidi application (as in Step 5.3).
- Issue it to Sam (as in Step 5.4).

**11.4 [Console] Presentation definition.** Create `insurance-policy-verification`, requesting the policy
attributes with the same trusted issuer. Test it with the verifier portal from Step 7 by setting
`DEFINITION_ID=insurance-policy-verification`.

### Step 12 [Claude]: insurance portal integration

**What:** a small **insurance VC verifier service** in the cluster (§4.4), plus customer-portal buttons:
- "Link my wallet" (OpenID4VP with `personal-data-verification`, then store `islinkedtogovwallet`)
- "Verify identity to file a claim" (OpenID4VP; unlocks the claim form)
- "Add policy card to wallet" (OpenID4VCI offer QR)

It could also have a clinic (partner) view that verifies a Policy Card.

**Who does the Policy Card issuance:** the VC integration, when the logged-in customer clicks "Add policy card
to wallet". Sam is always already in IS at this point, because the portal's login is IS. The flow is
Customer UI → (Platform GW) → **integration** → backend, then **integration** → IS. The backend never calls IS.

```
portal (browser, Sam's IS token) ─► Platform GW (checks JWT + user_action) ─► VC integration
   1. take the email from the token (sam@gmail.com)
   2. POST insurance-backend-svc:8082/insurance/customer/policy {username: email}   → POL-HEALTH-009
   3. PATCH IS /scim2/Users/{id}: ONLY policy_number, policy_type, coverage, valid_until (M2M token);
      name, password, TOTP and groups are untouched
   4. return the saved offer link: openid-credential-offer://?credential_offer_uri=https://<domain>/oid4vci/credential-offer/{offerId}
portal shows it as a QR ─► Heidi scans ─► Sam logs in to IS inside the wallet ─► IS signs the card from
                                                                                 the attributes written in step 3
```

This is a **data-sync integration**. The backend is the system of record. IS only gets a copy of the fields
it signs, synced **on demand**, so it's fresh at issuance. Later it can become **event-driven**: when a policy
changes (`/insurance/agent/policy/update`), push the change to IS.

A customer who **isn't** in IS (e.g. bought a policy at a branch) can't click the button. They either register
themselves (normal or wallet self-registration, use case 3), or an insurer **provisioning integration** creates
their account from backend data and sends an invite. A minimal account is needed in both cases, because the
wallet makes the customer log in to IS to collect the card.

#### Reusing the offer

A credential template has **one current offer** (`offerId`). The offer link contains no user and no secret.
It only says "this issuer offers an Insurance Policy Card". Who gets a card is decided by the login inside
the wallet. So **one link serves every customer**.

- **Setup (once):** create the template, then create its offer once (Console, or `POST …/vc-templates/{id}/offer`).
  Save the `offerId` in `credentials.json → IdentityServer740.vc.offers.insurance-policy`.
- **Each click:** return the saved link. No IS offer call.
- **Fallback:** if nothing is saved, `GET …/vc-templates/{id}` and use its `offerId`. Create a new offer only if
  the template has none.
- **Don't regenerate per click** (BOA does). The API calls this "generate or **regenerate**". If regenerating
  replaces the previous offer, Pam's click would break the QR still on Sam's screen. This isn't verified yet:
  at Step 11, create an offer twice and scan the first link to check. Reusing the offer is correct either way.

The link isn't tied to Sam: whoever logs in inside the wallet gets a card built from **their own** attributes.
Step 3 must therefore write to the same user who then logs in, which holds when the person who clicked is the
one scanning.

**Why a service:** the portal is a static SPA. The M2M secret and the IS calls must live in a backend. This is
what BOA's server does, without BOA's admin password and `postMessage('*')` shortcuts (§3.4).

### Step 13: Reset and demo run

- **Keep:** Sam's Person Identity and Policy Card credentials in Heidi.
- **Reset:** `islinkedtogovwallet=false` and clear `linkedwalletholders` on Sam. Delete Jane if she was
  JIT-provisioned or registered.
- **Run:** use the demo script in §5.6.

Credentials survive IS restarts and redeploys. They **don't** survive a hostname change, because the issuer
URL changes.

### 5.6 Demo script

| Step | Shows |
|---|---|
| 1. Portal → Sign in with Personal Wallet → scan with Heidi → logged in as Sam | Use case 1, passwordless |
| 2. Delete a test user, then wallet login again; the user reappears under Users | Use case 2, JIT |
| 3. Register → "Register with Digital Wallet" | Use case 3 |
| 4. Logged in with a password → "Verify identity to file claim" → QR → claim form unlocked; show the disclosed claims and `keyBinding` | Use case 4, standalone verification |
| 5. "Add policy card to wallet" → QR → Heidi shows the Insurance Policy Card | OpenID4VCI issuance |
| 6. Clinic (partner) view verifies Sam's health Policy Card | OpenID4VP for a third party |

**Reset before each run:** set `islinkedtogovwallet=false`, clear `linkedwalletholders`, delete any JIT or
registered test users, and keep Sam's Person Identity credential in Heidi. Credentials survive IS restarts;
they **don't survive a hostname change**, because of `iss`.

---

## 6. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Heidi: "untrusted verifier/issuer", aborts | Settings → Untrusted Issuer/Verifier → **Always Ask** |
| Verification `FAILED`, issuer not trusted | Trusted issuer URL ≠ credential `iss`. Usually the hostname changed after issuance. Re-issue, and fix the trusted issuer to `https://<domain>/oid4vci`. |
| Wallet can't load the QR request | IS not reachable from the phone. Check `https://<domain>/oid4vci/.well-known/openid-credential-issuer` from mobile data. Check the ngrok pod is running. |
| QR contains `is740.demo.choreolabs.com` or `localhost` | IS `[server] hostname` not switched; redeploy the chart |
| Wallet login succeeds but "user not found" | Subject attribute not set to `email`, or the email isn't on any local user (enable JIT) |
| Wallet-login session: `/scim2/Me` 404 | Expected for federated (wallet) users. Read and write attributes through the backend by looking up the email (BOA's `/me-extended` pattern), or enable JIT with local subject mapping. |
| `vc-verifications` 401/403 | M2M app not authorized for the VC Verification API scopes |
| Offer QR: wallet errors at token step | Digital Wallet application missing, wrong fixed client ID or redirect, or the template isn't authorized for it |
| Gateways reject tokens after the switch | Key manager issuer still `https://is740.demo.choreolabs.com`; re-run the switch |
| Browser shows the ngrok warning page | Free plan; click through once |
| Custom claim (e.g. `iban`, `home_address`) missing from the credential, or presentation can't match it | The VC dialect entry has a full-URL name (Console bug). Fix with runbook Step 11.2. |

---

## Open decisions / TODO

Also tracked in `use_cases/insurance/TODO.md`.

- [ ] Reserve the ngrok dev domain; add `credentials.json → ngrok`.
- [ ] ngrok agent Deployment and script (in the `iam` namespace).
- [ ] Chart: `[openid4vp]`, CORS, hostname variable; switch the is740 hostname to the ngrok domain everywhere (§4.3).
- [ ] In-cluster path to IS after the switch: out through ngrok, or CoreDNS plus a new cert SAN.
- [ ] Script the runbook's [Console] steps (5, 6, 8–11) into `setup-is-identity-resources.sh` (needs the presentation-definition and Digital Wallet IdP API payloads, captured from Console network calls).
- [ ] TOTP vs wallet step-1 conditional-auth script on InsuranceCustomerPortalApp.
- [ ] Verifier service (Ballerina or Node), and portal buttons and gating.
- [x] Insurance Policy Card: health cover, attributes `policy_number`, `policy_type`, `coverage`, `valid_until`; offer created once and reused.
- [ ] Policy Card sync: on demand in the VC integration first; event-driven on policy update later; optional provisioning integration for customers not yet in IS.
- [ ] **Bank expansion (after the insurance scenario works):** a separate bank verifier (its own IS or another OpenID4VP product) whose only link to this setup is a trusted issuer `https://<domain>/oid4vci` + JWKS. It needs a second public tunnel, because the free ngrok domain is used by is740.
