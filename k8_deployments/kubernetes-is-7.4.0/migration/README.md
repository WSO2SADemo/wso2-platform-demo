# IS 7.4.0-SNAPSHOT — extra schema

`openid4vp-presentation.sql` — OpenID4VP presentation tables used by the presentation dropins but
missing from the pack's own dbscripts. `scripts/deployment/02.1-deploy-is740.sh` applies it on every
run (additive, idempotent). Drop it once the official 7.4.0 dbscripts create these tables.

History: until 2026-11-19 this folder also held the 7.3.0 → 7.4.0 schema deltas (`shared.sql`,
`agent.sql`, `identity.sql`) used to migrate a copy of IS 7.3.0's databases. IS 7.3.0 was removed
from the demo that day; a fresh cluster now gets an empty 7.4.0 schema instead (see git history).
