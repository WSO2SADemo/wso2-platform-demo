#!/usr/bin/env python3
"""new-usecase.py <id> --brand "<Display Name>" [--from insurance] [options]

Scaffolds a new industry use-case pack use_cases/<id>/ by copying an existing pack (default insurance) and
renaming every identifier, so that the copy deploys side by side in the repo and is switchable with
scripts/usecase/switch-usecase.sh. The business content (backend data, MCP tools, agent prompts, UI texts,
RAG documents, B2B orgs) is NOT rewritten: that is the industry-usecase skill's next step, guided by
use_cases/<id>/REVIEW.md, which this script writes.

What it does (driven by the SOURCE manifest's "scaffold" section):
  * copies the source pack's git-tracked files minus scaffold.exclude, plus scaffold.external (files the source
    owns outside its directory, e.g. use_cases/b2busecase -> use_cases/<id>/b2b_portal, with ../.. depth fixed)
  * renames in file contents AND paths, case-preserving:
      brandDisplay "HealthGuard Insurance" -> --brand          typos insurnce/insurace -> <id>
      insurance/Insurance/INSURANCE -> <id> variants           HealthGuard -> --brand (prose) / BrandWord (identifiers)
      healthguard -> --slug                                    insu_ / @insu.demo.choreolabs.com / Insu_ -> --short
      external paths (use_cases/b2busecase, scripts/tools/ai-gw-smoke-test.sh) -> their in-pack paths
  * manifest: id, displayName, industry, scaffold (this pack's own spellings), audit.terms
  * identity.json: branding.palette (--primary/--accent, light/tint/onHero derived unless given),
    branding.heroPrompt (--hero-prompt <json> merged, BRAND_NAME, INDUSTRY), branding.heroImage (the
    login-hero.webp, made with cwebp from branding/login-hero.{png,jpg} when present)
  * README.md, TODO.md, REVIEW.md (leftover domain words per file); .gitignore line for b2b_portal/config.js
  * the A2A agent-pair scenario (Choreo Agent Manager), required for every pack:
    features/agent-manager/integrator-a2a/scenarios/<src>.json -> <id>.json, renamed, as a draft to rewrite
    (playbook Phase G.3; scripts/gen-scenarios.py checks it and writes runbooks/<id>.md)
  * checks: every JSON parses, every .sh passes bash -n, no source id/brand/short left in paths or contents

The target directory may already exist if it holds only branding/ (the hero image the user dropped in).
Nothing on the cluster is touched; credentials.json is not read or written.

Options:
  --brand "<name>"       display name of the fictional brand (required), e.g. "Solara Energía"
  --brand-word <Word>    identifier form (default: brand without accents/spaces, e.g. SolaraEnergia)
  --slug <slug>          lowercase form (default: brand-word lowercased, e.g. solaraenergia)
  --short <abc>          short prefix replacing insu_ / @insu.demo.choreolabs.com (default: first 4 letters of <id>)
  --industry "<text>"    heroPrompt INDUSTRY (e.g. "home electricity and gas supply")
  --primary/--accent     palette hex colours; --light/--tint/--on-hero override the derived ones
  --hero-prompt <file>   JSON object of heroPrompt values (see scripts/lib/is-branding/README.md)
  --dry-run              print what would be written, write nothing
"""
import argparse, fnmatch, json, os, re, shutil, subprocess, sys, unicodedata

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
UC = os.path.join(ROOT, "use_cases")


def die(msg):
    sys.exit(f"[ERROR] {msg}")


ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument("id")
ap.add_argument("--from", dest="src", default="insurance")
ap.add_argument("--brand", required=True)
ap.add_argument("--brand-word"); ap.add_argument("--slug"); ap.add_argument("--short"); ap.add_argument("--industry")
ap.add_argument("--primary"); ap.add_argument("--accent"); ap.add_argument("--light"); ap.add_argument("--tint")
ap.add_argument("--on-hero"); ap.add_argument("--hero-prompt"); ap.add_argument("--dry-run", action="store_true")
a = ap.parse_args()

NEW, SRC = a.id, a.src
if not re.fullmatch(r"[a-z][a-z0-9]{2,15}", NEW):
    die("id must be 3-16 chars, lowercase letters/digits, starting with a letter (it becomes k8s names, "
        "Ballerina packages, hosts and IS app names)")
SRC_DIR, DST_DIR = os.path.join(UC, SRC), os.path.join(UC, NEW)
src_manifest = json.load(open(os.path.join(SRC_DIR, "usecase.json")))
sc = src_manifest.get("scaffold") or die(f"use_cases/{SRC}/usecase.json has no 'scaffold' section")
if SRC in NEW or NEW in SRC:
    die(f"id '{NEW}' overlaps the source id '{SRC}' — renames would be ambiguous")

ascii_ = lambda s: unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode()
BRAND = a.brand
WORD = a.brand_word or "".join(w[:1].upper() + w[1:] for w in re.split(r"[^A-Za-z0-9]+", ascii_(BRAND)) if w)
SLUG = a.slug or WORD.lower()
SHORT = a.short or NEW[:4]
if not re.fullmatch(r"[a-z]{2,6}", SHORT): die("--short must be 2-6 lowercase letters")
if not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", WORD): die("--brand-word must be letters/digits")
cap = lambda s: s[:1].upper() + s[1:]

if os.path.isdir(DST_DIR):
    extra = [e for e in os.listdir(DST_DIR) if e not in ("branding", ".DS_Store")]
    if extra: die(f"use_cases/{NEW} already exists with {extra} — remove it first (only branding/ may pre-exist)")

# ---------------------------------------------------------------- replacement rules (order matters)
ext_map = {p: f"use_cases/{NEW}/{d}" for p, d in (sc.get("external") or {}).items()}
src_brand, src_short = sc["brand"], sc["short"]
IDENT = re.compile(r"[A-Za-z0-9]")


def brand_sub(m):
    s, i, j = m.string, m.start(), m.end()
    before, after = s[i - 1:i], s[j:j + 1]
    after2 = s[j + 1:j + 2]
    ident = (before in "-_/@" and before != "") or (after in "-_/@" and after != "") \
        or (after == "." and bool(IDENT.match(after2))) or bool(IDENT.match(before)) or bool(IDENT.match(after))
    return WORD if ident else BRAND


RULES = [(re.escape(p), v) for p, v in sorted(ext_map.items(), key=lambda kv: -len(kv[0]))]


# Kubernetes names generated by `bal build` (cloud=k8s): package name, "_" -> "-", first 15 characters
# (insurance_ai_guardrailed_agent -> insurance-ai-gu-deployment / svc + hpa insurance-ai-gu). Renaming the
# truncated SOURCE name gives a wrong one (energy-ai-gu instead of energy-ai-guard), so map each source
# package's generated name to the new package's — before the id rule below rewrites it. Hit 2026-11-22.
def c2c(pkg):
    return pkg.replace("_", "-")[:15].rstrip("-")


def _pkg_name(toml_path):
    m = re.search(r'(?ms)^\[package\].*?^name\s*=\s*"([^"]+)"', open(os.path.join(ROOT, toml_path)).read())
    return m.group(1) if m else None


for _toml in subprocess.run(["git", "-C", ROOT, "ls-files", "--", f"use_cases/{SRC}"], capture_output=True,
                            text=True, check=True).stdout.split():
    if os.path.basename(_toml) != "Ballerina.toml" or not (_pkg := _pkg_name(_toml)):
        continue
    _old, _new = c2c(_pkg), c2c(_pkg.replace(SRC, NEW))
    if _old != _new and _new != _old.replace(SRC, NEW):
        RULES.append((rf"{re.escape(_old)}(?=-deployment|[^a-z0-9-]|$)", _new))
# safety net: a source still using <brand>-<source>.com (insurance did until 2026-11-22) must not yield a maybe-real
# domain like solaraenergia-energy.com. Demo contact addresses live on the company's demo zone
# (support@support.demo.choreolabs.com, claims.demo.choreolabs.com ...) and contain no source names, so they copy as-is.
RULES.append((rf"{re.escape(src_brand.lower())}-{re.escape(SRC)}\.com", "support.demo.choreolabs.com"))
RULES.append((re.escape(sc["brandDisplay"]), BRAND))
for t in sc.get("typos", []):
    RULES += [(re.escape(t), NEW), (re.escape(cap(t)), cap(NEW)), (re.escape(t.upper()), NEW.upper())]
# brand + short BEFORE the id: a source whose brand/short contains its id (tax: CivicaTaxAgency, ctax) otherwise
# yields CivicaRetailAgency / cretail (hit 2026-12-04, retail scaffolded from tax).
RULES += [(re.escape(src_brand), brand_sub), (re.escape(src_brand.lower()), SLUG), (re.escape(src_brand.upper()), WORD.upper())]
RULES += [(rf"(?<![A-Za-z0-9]){src_short}(?=[_.@-])", SHORT), (rf"(?<![A-Za-z0-9]){cap(src_short)}(?=[_A-Z])", cap(SHORT))]
# English words that contain a source id are not identifiers (tax: "syntax")
RULES += [(rf"(?<!SYN){re.escape(SRC.upper())}", NEW.upper()), (rf"(?<!Syn){re.escape(cap(SRC))}", cap(NEW)),
          (rf"(?<![Ss]yn){re.escape(SRC)}", NEW)]
RULES = [(re.compile(p), v) for p, v in RULES]
LEFTOVER = re.compile("|".join([re.escape(SRC), re.escape(src_brand)] + [re.escape(t) for t in sc.get("typos", [])]
                               + [rf"(?<![A-Za-z0-9]){src_short}(?=[_.@-])"]), re.I)


def rename(text):
    n = 0
    for rx, v in RULES:
        text, k = rx.subn(v, text); n += k
    return text, n


# ---------------------------------------------------------------- file list
def tracked(path):
    out = subprocess.run(["git", "-C", ROOT, "ls-files", "-z", "--", path], capture_output=True, check=True).stdout
    return [p for p in out.decode().split("\0") if p]


def excluded(rel):
    return any(fnmatch.fnmatch(rel, g) or ("/" not in g and fnmatch.fnmatch(os.path.basename(rel), g))
               for g in sc.get("exclude", []))


plan = []  # (src_abs, dst_rel_in_repo, depth_delta)
for f in tracked(f"use_cases/{SRC}"):
    rel = os.path.relpath(f, f"use_cases/{SRC}")
    if excluded(rel): continue
    plan.append((f, f"use_cases/{NEW}/{rename(rel)[0]}", 0))
for p, d in ext_map.items():
    files = tracked(p) or die(f"scaffold.external {p} has no tracked files")
    for f in files:
        sub = os.path.relpath(f, p) if f != p else ""
        dst = os.path.join(d, rename(sub)[0]) if sub else d
        delta = dst.count("/") - f.count("/")
        plan.append((f, dst, delta))

dsts = [d for _, d, _ in plan]
if len(set(dsts)) != len(dsts): die("two source files map to the same destination path")
bad_paths = [d for d in dsts if LEFTOVER.search(d.replace(f"use_cases/{NEW}/", ""))]
if bad_paths: die(f"paths still carrying the source names: {bad_paths[:5]}")

# ---------------------------------------------------------------- copy + rename
DEPTH = re.compile(r"(?<!\.\./)(?<!\.)\.\./\.\.(?!/\.\.)")
written, total_subs, binaries = [], 0, 0
for src, dst, delta in plan:
    raw = open(os.path.join(ROOT, src), "rb").read()
    out = os.path.join(ROOT, dst)
    try:
        if b"\0" in raw: raise UnicodeDecodeError("nul", b"", 0, 1, "binary")
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        binaries += 1
        if not a.dry_run:
            os.makedirs(os.path.dirname(out), exist_ok=True); shutil.copy2(os.path.join(ROOT, src), out)
        written.append(dst); continue
    text, n = rename(text); total_subs += n
    if delta > 0 and dst.endswith(".sh"):
        text = DEPTH.sub("../.." + "/.." * delta, text)
    if not a.dry_run:
        os.makedirs(os.path.dirname(out), exist_ok=True)
        open(out, "w").write(text); shutil.copymode(os.path.join(ROOT, src), out)
    written.append(dst)

print(f"[OK]    {len(written)} files ({binaries} binary) from use_cases/{SRC} (+{len(ext_map)} external) -> "
      f"use_cases/{NEW}, {total_subs} renames  [brand '{BRAND}' / {WORD} / {SLUG}, short {SHORT}]")
if a.dry_run:
    for d in written[:25]: print("        ", d)
    print(f"         ... ({len(written)} total) — dry run, nothing written"); sys.exit(0)


# ---------------------------------------------------------------- manifest
def jload(p): return json.load(open(p))


def jsave(p, d): open(p, "w").write(json.dumps(d, indent=2, ensure_ascii=False) + "\n")


mp = os.path.join(DST_DIR, "usecase.json"); m = jload(mp)
m["id"], m["displayName"], m["industry"] = NEW, BRAND, NEW
m["scaffold"] = {"_doc": sc["_doc"].replace(f"--from {SRC}", f"--from {NEW}"), "brand": WORD, "brandDisplay": BRAND, "short": SHORT, "typos": [],
                 "external": {}, "exclude": sc.get("exclude", []),
                 "review": ["TODO: this industry's domain words, reported when this pack is the source of another"]}
terms = [t for t in m.get("audit", {}).get("terms", []) if not LEFTOVER.search(t) and t.lower() not in ("insur",)]
m.setdefault("audit", {})["terms"] = list(dict.fromkeys([NEW, f"{SHORT}_", f"{SHORT}.demo.choreolabs.com", SLUG] + terms))
jsave(mp, m)

# ---------------------------------------------------------------- identity.json branding
def mix(hexc, frac):  # mix with white
    r, g, b = (int(hexc[i:i + 2], 16) for i in (1, 3, 5))
    return "#%02x%02x%02x" % tuple(round(c + (255 - c) * frac) for c in (r, g, b))


ip = os.path.join(DST_DIR, "identity.json")
if os.path.exists(ip):
    ident = jload(ip); br = ident.setdefault("branding", {})
    pal = br.setdefault("palette", {})
    for k, v in (("primary", a.primary), ("accent", a.accent)):
        if v:
            if not re.fullmatch(r"#[0-9a-fA-F]{6}", v): die(f"--{k} must be #rrggbb")
            pal[k] = v.lower()
    if a.primary or a.accent:
        pal["light"] = a.light or mix(pal["primary"], 0.85)
        pal["tint"] = a.tint or mix(pal["primary"], 0.96)
        pal["onHero"] = a.on_hero or mix(pal["accent"], 0.82)
    hp = br.setdefault("heroPrompt", {})
    if a.hero_prompt: hp.update(jload(a.hero_prompt))
    else: print(f"[WARN]  branding.heroPrompt still has the {SRC} scene — pass --hero-prompt or edit identity.json")
    hp["BRAND_NAME"] = BRAND
    if a.industry: hp["INDUSTRY"] = a.industry
    bdir = os.path.join(DST_DIR, "branding"); os.makedirs(bdir, exist_ok=True)
    orig = next((os.path.join(bdir, f"login-hero.{e}") for e in ("png", "jpg", "jpeg")
                 if os.path.exists(os.path.join(bdir, f"login-hero.{e}"))), None)
    webp = os.path.join(bdir, "login-hero.webp")
    if orig and not os.path.exists(webp):
        if shutil.which("cwebp"):
            # busy photos compress worse: step down until the WebP fits the ~50 KB page cap (<= 28 KB)
            for q, w in ((50, 1200), (40, 1200), (45, 1000), (38, 1000), (32, 900), (28, 800)):
                subprocess.run(["cwebp", "-quiet", "-q", str(q), "-resize", str(w), "0", orig, "-o", webp], check=True)
                if os.path.getsize(webp) <= 28_000: break
            print(f"[OK]    hero: {os.path.relpath(webp, ROOT)} ({os.path.getsize(webp) // 1024} KB, cwebp -q {q} "
                  f"-resize {w} 0) from {os.path.basename(orig)}")
        else:
            print("[WARN]  cwebp not installed (brew install webp) — login-hero.webp not made")
    br["heroImage"] = {"file": "branding/login-hero.webp",
                       "_doc": "embedded as a data: URI — IS caps the page at ~50 KB, so a ~27 KB WebP "
                               "(cwebp -q 50 -resize 1200 0); without the file the page uses the palette gradient"}
    if not os.path.exists(webp):
        print(f"[INFO]  no hero image yet — the prompt: scripts/usecase/hero-image-prompt.sh {NEW} "
              "(fill branding.heroPrompt first, skill usecase-image-prompt)")
    jsave(ip, ident)

# ---------------------------------------------------------------- README / TODO / REVIEW
open(os.path.join(DST_DIR, "README.md"), "w").write(f"""# {BRAND} — {NEW} use case

Scaffolded {subprocess.run(['date', '+%Y-%m-%d'], capture_output=True, text=True).stdout.strip()} from `use_cases/{SRC}` by
`scripts/usecase/new-usecase.py` (skill `industry-usecase`). Same building blocks as {SRC}: customer and
employee portals, customer + internal AI agents (OBO, MCP, RAG), guardrail lab, durable workflow, B2B partner
orgs, wallet (VC) login — on the shared platform (IS 7.4, APIM AIO, Platform GW, AI Gateway, ICP, Temporal).

- Manifest: `usecase.json` (owned objects, deploy steps, smoke checks); identity: `identity.json`
- Deploy / switch: `scripts/usecase/switch-usecase.sh {NEW}` (tears down the active use case first)
- Status / audit: `scripts/usecase/status-usecase.sh {NEW}`, `scripts/usecase/audit-usecase.sh`
- Open domain rewrites: `REVIEW.md` (delete it when done); open items: `TODO.md`
""")
open(os.path.join(DST_DIR, "TODO.md"), "w").write(
    f"# {BRAND} ({NEW}) — open items\n\n"
    f"- [ ] A2A agent pair (Choreo Agent Manager): rewrite the draft "
    f"`features/agent-manager/integrator-a2a/scenarios/{NEW}.json` once `{NEW}mcp` exists, then "
    f"`scripts/gen-scenarios.py` + `run-local.sh {NEW}` + `test.sh {NEW}` (playbook Phase G.3)\n")

# ---------------------------------------------------------------- A2A scenario draft (every pack has one)
A2A = os.path.join(ROOT, "features/agent-manager/integrator-a2a/scenarios")
a2a_src, a2a_dst = os.path.join(A2A, f"{SRC}.json"), os.path.join(A2A, f"{NEW}.json")
if os.path.exists(a2a_dst):
    print(f"[INFO]  A2A scenario {NEW}.json already exists, left as is")
elif os.path.exists(a2a_src):
    text, _ = rename(open(a2a_src, encoding="utf-8").read())
    draft = json.loads(text)
    draft["mcpServer"].pop("backendFolder", None)  # new packs' <id>mcp is self-contained (insurancemcp is not)
    draft["draft"] = f"copied from {SRC}.json by new-usecase.py: rewrite it, then remove this key"
    open(a2a_dst, "w").write(json.dumps(draft, indent=2, ensure_ascii=False) + "\n")
    written.append(os.path.relpath(a2a_dst, ROOT))
    print(f"[OK]    A2A scenario draft features/agent-manager/integrator-a2a/scenarios/{NEW}.json (rewrite: TODO.md)")
else:
    print(f"[WARN]  no A2A scenario {SRC}.json to copy; write scenarios/{NEW}.json by hand (playbook Phase G.3)")

review = sc.get("review", [])
rx = re.compile("|".join(re.escape(w) for w in review), re.I) if review else None
rows = []
for d in written:
    p = os.path.join(ROOT, d)
    try: t = open(p, encoding="utf-8").read()
    except (UnicodeDecodeError, IsADirectoryError): continue
    left = len(LEFTOVER.findall(t))
    hits = {}
    if rx:
        for w in rx.findall(t): hits[w.lower()] = hits.get(w.lower(), 0) + 1
    if hits or left: rows.append((sum(hits.values()) + left, d.replace(f"use_cases/{NEW}/", ""), hits, left))
rows.sort(key=lambda r: -r[0])
with open(os.path.join(DST_DIR, "REVIEW.md"), "w") as fh:
    fh.write(f"# {NEW}: domain words left from {SRC}\n\nWritten by new-usecase.py. Rewrite each file's {SRC} "
             f"business content for {NEW} (data, prompts, UI texts, docs, B2B orgs), then delete this file.\n\n"
             "| hits | file | words |\n|---:|---|---|\n")
    for n, f, hits, left in rows:
        words = ", ".join(f"{k} {v}" for k, v in sorted(hits.items(), key=lambda kv: -kv[1]))
        if left: words = f"**source names {left}**, " + words
        fh.write(f"| {n} | {f} | {words} |\n")

gi = os.path.join(ROOT, ".gitignore"); line = "use_cases/*/b2b_portal/config.js"
if "use_cases/b2busecase" in ext_map and line not in open(gi).read():
    open(gi, "a").write(f"# generated by use_cases/<id>/b2b_portal/deploy.sh (machine-specific IS host + ids)\n{line}\n")

# ---------------------------------------------------------------- checks
errs = []
for d in written:
    p = os.path.join(ROOT, d)
    if d.endswith(".json"):
        src = next((s for s, dd, _ in plan if dd == d), None)  # None: the A2A scenario draft
        try: src and json.load(open(os.path.join(ROOT, src)))
        except Exception: continue  # was not valid JSON in the source either (e.g. JSONC)
        try: json.load(open(p))
        except Exception as e: errs.append(f"{d}: JSON {e}")
    if d.endswith(".sh") and subprocess.run(["bash", "-n", p], capture_output=True).returncode:
        errs.append(f"{d}: bash -n failed")
left = [r for r in rows if r[3]]
for n, f, _, l in left: errs.append(f"{f}: {l} source names left (id/brand/short)")
print(f"[OK]    REVIEW.md: {len(rows)} files with {SRC} domain words to rewrite")
for e in errs: print("[ERROR] " + e)
print(f"[INFO]  hosts: {', '.join(m.get('hosts', []))}")
print(f"[INFO]  next: rewrite the domain content (REVIEW.md), then scripts/usecase/switch-usecase.sh {NEW}")
sys.exit(1 if errs else 0)
