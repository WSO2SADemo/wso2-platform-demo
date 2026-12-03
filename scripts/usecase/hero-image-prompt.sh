#!/usr/bin/env bash
# hero-image-prompt.sh <usecase-id> [--check]
#
# The IS login page of a use case shows a hero image: use_cases/<id>/branding/login-hero.(jpg|jpeg|png|webp).
# This prints the image-generation prompt for it (ChatGPT etc.): the reusable template
# scripts/lib/is-branding/hero-image-prompt.txt filled with the use case's identity.json
# branding.heroPrompt values (colours come from branding.palette), plus the placeholder -> value table.
# The filled prompt is also written next to where the image belongs (login-hero.prompt.txt).
#   --check  print only when the image is missing (deploy-usecase.sh runs this on every deploy/switch);
#            never fails the deploy — the page falls back to branding.heroImage.fallbackUrl or a gradient
set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
UC=${1:?usage: $0 <usecase-id> [--check]}; CHECK=0; [[ "${2:-}" == --check ]] && CHECK=1
DIR="$(uc_dir "$UC")"; I="$DIR/identity.json"; TPL="$ROOT_DIR/scripts/lib/is-branding/hero-image-prompt.txt"
IMG=$(ls "$DIR"/branding/login-hero.{jpg,jpeg,png,webp} 2>/dev/null | head -1)
if [[ $CHECK == 1 && -n "$IMG" ]]; then ok "login hero image: ${IMG#$ROOT_DIR/}"; exit 0; fi
[[ -f "$I" ]] || { warn "no $I — cannot build the hero-image prompt"; exit 0; }
jq -e '.branding.heroPrompt' "$I" >/dev/null || { warn "$UC identity.json has no branding.heroPrompt — add one (see scripts/lib/is-branding/README.md)"; exit 0; }
VALUES=$(jq -c '.branding as $b | ($b.heroPrompt + {PRIMARY_HEX:$b.palette.primary, ACCENT_HEX:$b.palette.accent}) | del(._doc)' "$I")
PROMPT=$(python3 - "$TPL" "$VALUES" <<'PY'
import sys,json,re
t=open(sys.argv[1]).read(); v=json.loads(sys.argv[2])
miss=sorted(set(re.findall(r'\{([A-Z_]+)\}',t))-set(v))
if miss: sys.exit("missing heroPrompt values: "+", ".join(miss))
print(re.sub(r'\{([A-Z_]+)\}', lambda m: str(v[m.group(1)]), t), end='')
PY
) || { warn "hero-image prompt for $UC: $PROMPT"; exit 0; }
mkdir -p "$DIR/branding"; printf '%s\n' "$PROMPT" > "$DIR/branding/login-hero.prompt.txt"
[[ $CHECK == 1 ]] && warn "use case '$UC' has no login hero image (use_cases/$UC/branding/login-hero.jpg) — the login page uses its fallback. Generate one with this prompt:"
echo "------------------------------------------------ hero image prompt ($UC)"
printf '%s\n' "$PROMPT"
echo "------------------------------------------------ placeholder -> value"
jq -r 'to_entries[] | "  {\(.key)}  \(.value)"' <<<"$VALUES"
echo "------------------------------------------------"
echo "  Save the image as use_cases/$UC/branding/login-hero.jpg (landscape, >= 1536x1024), then the embedded copy:"
echo "    cwebp -q 50 -resize 1200 0 use_cases/$UC/branding/login-hero.jpg -o use_cases/$UC/branding/login-hero.webp"
echo "  (IS refuses login pages above ~50 KB) and set identity.json branding.heroImage.file to branding/login-hero.webp."
echo "  Zoom in first: if the generator added text or numbers, ask it to remove them."
echo "  (prompt also saved to use_cases/$UC/branding/login-hero.prompt.txt)"
