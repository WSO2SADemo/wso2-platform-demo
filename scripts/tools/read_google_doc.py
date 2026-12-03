#!/usr/bin/env python3
"""Read a Google Doc (by URL or ID) and print it as plain text / light markdown.

Auth: an installed-app OAuth client + cached token with Docs/Drive scopes.
Paths come from credentials.json -> googleDocs.{clientSecretFile,tokenFile},
falling back to the rfp-tool's client/token (/Users/ramindu/wso2/libs/rfp-tool).
NOTE: credentials.json -> google is the IS *login* web client, not usable here.

Usage:
  /usr/bin/python3 scripts/tools/read_google_doc.py <doc-url-or-id> [--comments] [--out FILE]
"""
import argparse
import json
import os
import pickle
import re
import sys

from google.auth.transport.requests import Request
from google_auth_oauthlib.flow import InstalledAppFlow
from googleapiclient.discovery import build

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
RFP_TOOL = "/Users/ramindu/wso2/libs/rfp-tool"
SCOPES = [
    "https://www.googleapis.com/auth/spreadsheets",
    "https://www.googleapis.com/auth/documents",
    "https://www.googleapis.com/auth/drive",
]


def auth_paths():
    cfg = {}
    try:
        with open(os.path.join(REPO_ROOT, "credentials.json")) as f:
            cfg = json.load(f).get("googleDocs", {}) or {}
    except (OSError, ValueError):
        pass
    client = cfg.get("clientSecretFile")
    if not client:
        matches = [f for f in os.listdir(RFP_TOOL) if f.startswith("client_secret_") and f.endswith(".json")]
        client = os.path.join(RFP_TOOL, matches[0]) if matches else None
    token = cfg.get("tokenFile") or os.path.join(RFP_TOOL, "token.pickle")
    return client, token


def get_creds():
    client, token = auth_paths()
    creds = None
    if os.path.exists(token):
        with open(token, "rb") as f:
            creds = pickle.load(f)
    if creds and creds.valid:
        return creds
    if creds and creds.expired and creds.refresh_token:
        creds.refresh(Request())
    else:
        if not client or not os.path.exists(client):
            sys.exit("No OAuth client secret found (set credentials.json googleDocs.clientSecretFile)")
        creds = InstalledAppFlow.from_client_secrets_file(client, SCOPES).run_local_server(port=0)
    with open(token, "wb") as f:
        pickle.dump(creds, f)
    return creds


def doc_id_of(arg):
    m = re.search(r"/document/d/([a-zA-Z0-9_-]+)", arg)
    return m.group(1) if m else arg


def para_text(para):
    text = "".join(r.get("textRun", {}).get("content", "") for r in para.get("elements", []))
    style = para.get("paragraphStyle", {}).get("namedStyleType", "")
    if style.startswith("HEADING_") and text.strip():
        return "#" * int(style.split("_")[1]) + " " + text
    if style == "TITLE" and text.strip():
        return "# " + text
    if "bullet" in para and text.strip():
        return "  " * para["bullet"].get("nestingLevel", 0) + "- " + text
    return text


def render(content, out):
    for el in content:
        if "paragraph" in el:
            out.append(para_text(el["paragraph"]))
        elif "table" in el:
            for row in el["table"].get("tableRows", []):
                cells = []
                for cell in row.get("tableCells", []):
                    sub = []
                    render(cell.get("content", []), sub)
                    cells.append(" ".join("".join(sub).split()))
                out.append("| " + " | ".join(cells) + " |\n")
            out.append("\n")
        elif "tableOfContents" in el:
            continue


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("doc")
    ap.add_argument("--comments", action="store_true", help="also list Drive comments/replies")
    ap.add_argument("--out", help="write to file instead of stdout")
    a = ap.parse_args()

    creds = get_creds()
    doc_id = doc_id_of(a.doc)
    doc = build("docs", "v1", credentials=creds).documents().get(
        documentId=doc_id, includeTabsContent=True).execute()

    out = [f"# {doc.get('title', '')}\n\n"]
    tabs = doc.get("tabs") or []
    if tabs:
        stack = list(tabs)
        while stack:
            tab = stack.pop(0)
            if len(tabs) > 1 or tab.get("childTabs"):
                out.append(f"\n## [Tab] {tab['tabProperties'].get('title', '')}\n\n")
            render(tab.get("documentTab", {}).get("body", {}).get("content", []), out)
            stack[0:0] = tab.get("childTabs", [])
    else:
        render(doc.get("body", {}).get("content", []), out)

    if a.comments:
        drive = build("drive", "v3", credentials=creds)
        resp = drive.comments().list(
            fileId=doc_id, includeDeleted=False, pageSize=100,
            fields="comments(author/displayName,content,quotedFileContent/value,resolved,replies(author/displayName,content))",
        ).execute()
        out.append("\n\n## Comments\n\n")
        for c in resp.get("comments", []):
            quote = (c.get("quotedFileContent") or {}).get("value", "")
            out.append(f"- {'[resolved] ' if c.get('resolved') else ''}{c['author']['displayName']}: {c['content']}"
                       + (f"  (on: \"{quote[:120]}\")" if quote else "") + "\n")
            for r in c.get("replies", []):
                out.append(f"  - {r['author']['displayName']}: {r.get('content', '')}\n")

    text = "".join(out)
    if a.out:
        with open(a.out, "w") as f:
            f.write(text)
        print(f"wrote {len(text)} chars to {a.out}")
    else:
        print(text)


if __name__ == "__main__":
    main()
