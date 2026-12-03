#!/usr/bin/env python3
"""build-login-branding.py <identity.json> [--org <b2b-org-key>] [--name <app-uuid|org-id>] [--hero auto|file|url|none]

Prints an IS Branding Preference payload (type APP, or ORG with --org) for a use case's login page: the shared
layout in scripts/lib/is-branding/login-page/ filled from identity.json:

  branding.palette   primary, accent, light, tint (+ optional onHero, the hero paragraph colour; default light)
  branding.page      displayName, siteTitle, font, the page texts (tagline, hero*, register*, support*),
                     optional chatWidget.tawkTo (property/widget id; off when absent),
                     optional org {displayName, siteTitle, tagline, registerText} with {name} = org name
  branding.heroImage file (relative to the use case dir, embedded as a data: URI), fallbackUrl
  b2b.organizations[].palette   for --org (the org page uses the org's palette everywhere)

--hero: auto (default) = the file if present, else fallbackUrl, else gradient only; file/url/none force one.
"""
import argparse, base64, json, mimetypes, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TPL = os.path.join(HERE, "login-page")
# IS 7.4 refuses (HTTP 500, BPM-65004) a branding preference above ~50-60 KB (measured 2026-11-20: 48.9 KB
# saved, 61 KB+ failed) — so the embedded hero must be small: WebP ~1200 px wide, quality ~50 (~27 KB):
#   cwebp -q 50 -resize 1200 0 login-hero.png -o login-hero.webp
MAX_PAYLOAD_BYTES = 48_000

ap = argparse.ArgumentParser()
ap.add_argument("identity"); ap.add_argument("--org"); ap.add_argument("--name", default="PLACEHOLDER-UUID")
ap.add_argument("--hero", default="auto", choices=["auto", "file", "url", "none"])
a = ap.parse_args()

ident = json.load(open(a.identity)); uc_dir = os.path.dirname(os.path.abspath(a.identity))
b = ident.get("branding") or sys.exit("identity.json has no branding")
page = b.get("page") or sys.exit("identity.json has no branding.page")
pal = dict(b["palette"])
org = None
if a.org:
    org = next((o for o in ident.get("b2b", {}).get("organizations", []) if o["key"] == a.org), None) \
        or sys.exit(f"no b2b organization with key {a.org}")
    pal = dict(org["palette"])  # org palettes carry no onHero -> light
pal.setdefault("onHero", pal["light"])

def read(n): return open(os.path.join(TPL, n)).read()

def fill(text, values):
    def sub(m):
        k = m.group(1)
        if k not in values: sys.exit(f"login-page template: no value for {{{{{k}}}}}")
        return values[k]
    return re.sub(r"\{\{([A-Z_]+)\}\}", sub, text)

# hero image layer
hero = ""
hi = b.get("heroImage") or {}
f = os.path.join(uc_dir, hi["file"]) if hi.get("file") else None
if a.hero in ("auto", "file") and f and os.path.exists(f):
    data = open(f, "rb").read()
    mime = mimetypes.guess_type(f)[0] or ("image/webp" if f.endswith(".webp") else "image/jpeg")
    hero = f"url('data:{mime};base64,{base64.b64encode(data).decode()}')"
elif a.hero == "file":
    sys.exit(f"--hero file: {f} not found")
elif a.hero in ("auto", "url") and hi.get("fallbackUrl"):
    hero = f"url('{hi['fallbackUrl']}')"
hero_layer = f"{hero} center/cover no-repeat,\n    " if hero else ""

texts = {k: page[k] for k in ("tagline", "heroAlt", "heroTitle", "heroText", "registerTitle", "registerText",
                               "registerButton", "supportTitle", "supportText", "supportEmail", "supportButton")}
display, site = page["displayName"], page.get("siteTitle", page["displayName"])
if org:
    o = page.get("org", {}); n = org["name"]
    for k in ("tagline", "registerText"):
        if k in o: texts[k] = o[k].replace("{name}", n)
    display = o.get("displayName", "{name}").replace("{name}", n)
    site = o.get("siteTitle", "{name}").replace("{name}", n)

up = lambda k: re.sub(r"([A-Z])", r"_\1", k).upper()
values = {up(k): v for k, v in texts.items()}
p = pal["primary"]
values.update(PRIMARY=p, ACCENT=pal["accent"], LIGHT=pal["light"], TINT=pal["tint"], ON_HERO=pal["onHero"],
              PRIMARY_RGB=",".join(str(int(p[i:i + 2], 16)) for i in (1, 3, 5)),
              FONT=page.get("font", "Inter"), HERO_LAYER=hero_layer)
tawk = (page.get("chatWidget") or {}).get("tawkTo")
values["CHAT_WIDGET_JS"] = fill(read("chat-tawkto.js"), {"TAWKTO_PROPERTY": tawk}) if tawk else ""

font = page.get("font", "Inter")
theme = {
    "activeTheme": "LIGHT",
    "LIGHT": {
        "colors": {
            "primary": {"main": p},
            "secondary": {"main": pal["accent"]},
            "background": {"body": {"main": pal["tint"]}, "surface": {"main": "#ffffff"}},
            "text": {"primary": "#1f2937", "secondary": "#6b7280"},
            "outlined": {"default": pal["light"]},
        },
        "typography": {"font": {"fontFamily": f"{font}, sans-serif"}},
        "buttons": {"primary": {"base": {"font": {"color": "#ffffff"}, "border": {"borderRadius": "12px"}}}},
        "inputs": {"base": {"background": {"backgroundColor": "#ffffff"}, "border": {"borderRadius": "12px"}}},
    },
}
payload = {
    "type": "ORG" if org else "APP",
    "name": a.name,
    "locale": "en-US",
    "preference": {
        "theme": theme,
        "layout": {"activeLayout": "custom", "content": {
            "html": fill(read("layout.html"), values),
            "css": fill(read("layout.css"), values),
            "js": fill(read("layout.js"), values)}},
        "organizationDetails": {"displayName": display, "siteTitle": site},
    },
}
out = json.dumps(payload)
if len(out) > MAX_PAYLOAD_BYTES and hero.startswith("url('data:"):
    print(f"[WARN]  login page with the embedded {hi['file']} is {len(out)} bytes (> {MAX_PAYLOAD_BYTES}, IS refuses it) — "
          "using heroImage.fallbackUrl / gradient instead. Shrink it: cwebp -q 50 -resize 1200 0 <in> -o <out>.webp", file=sys.stderr)
    fb = f"url('{hi['fallbackUrl']}') center/cover no-repeat,\n    " if hi.get("fallbackUrl") else ""
    css = payload["preference"]["layout"]["content"]["css"]
    payload["preference"]["layout"]["content"]["css"] = css.replace(hero_layer, fb)
    out = json.dumps(payload)
print(out)
