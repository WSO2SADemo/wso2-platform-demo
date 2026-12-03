---
name: google-doc-reader
description: Whenever the user shares a docs.google.com/document/d/... link (requirements, design notes, guides) or asks to read a Google Doc, read it with scripts/tools/read_google_doc.py (OAuth client + token from credentials.json googleDocs) instead of the claude.ai Google Drive connector or WebFetch. Use this before saying a Google Doc can't be read, and before asking the user to paste its contents or re-authorize a connector.
---

# Reading Google Docs

The claude.ai Google Drive connector often needs re-auth, and WebFetch can't reach private
docs. This repo has its own reader that uses an installed-app OAuth client and a cached token
(scopes for Docs, Drive and Sheets).

## Run

```bash
cd /Users/ramindu/wso2/general_demo/demo_resources/k8-artefacts-apim-bi-elk
/usr/bin/python3 scripts/tools/read_google_doc.py "<doc URL or ID>" --comments --out <scratchpad>/doc.md 2>/dev/null
```

Then Read the output file.

- Use `/usr/bin/python3` (3.9). It's the interpreter that has `googleapiclient` and
  `google_auth_oauthlib` installed. Homebrew `python3` doesn't. The FutureWarnings about
  Python 3.9 on stderr are harmless.
- `--comments` adds the doc's comments and replies from the Drive API. `--out` writes the
  result to a file instead of stdout; prefer it for long docs.
- Output is light markdown: headings become `#`, bullets become `-`, tables become `| ... |`,
  and each doc tab gets a `## [Tab]` section.
- **Images aren't extracted.** Screenshots of Console forms, such as "Enter the following
  details", come through as blank. Say so when steps refer to them. Don't make up their values.

## Auth

- Paths come from `credentials.json` → `googleDocs.clientSecretFile` and
  `googleDocs.tokenFile`. Today both point into `/Users/ramindu/wso2/libs/rfp-tool/`, the
  same client and token that tool's `read_doc.py` and `sheet_cli.py` use.
- If `googleDocs` is missing, the script falls back to those rfp-tool paths.
- **Don't use `credentials.json` → `google`.** That's the WSO2 IS *Google-login* web client,
  whose redirect is IS `/commonauth`. It can't call the Docs API.
- The token refreshes itself and is saved back to the token file.
- If the refresh token is revoked, the script opens a browser consent page
  (`run_local_server`). That needs the user at the machine, so tell them rather than retrying
  in a loop.

## Also works for

Docs shared with the authorizing Google account, including ones you can only view. For Sheets,
use `/Users/ramindu/wso2/libs/rfp-tool/sheet_cli.py`, which uses the same token.
