---
name: usecase-image-prompt
description: Whenever the user asks for the image prompt / login image prompt / hero image prompt for a use case (e.g. "give me the prompt for insurance use case images", "prompt for banking login image"), produce the ChatGPT image-generation prompt from the reusable template scripts/lib/is-branding/hero-image-prompt.txt filled with that use case's values. Use this before writing a hero-image prompt from scratch or from memory.
---

# Use-case login (hero) image prompt

The IS login page of each use case shows a hero image at `use_cases/<id>/branding/login-hero.jpg`.
The prompt that generates it comes from one reusable template, filled per use case:

| What | Where |
|---|---|
| Template (`{UPPER_SNAKE}` placeholders) | `scripts/lib/is-branding/hero-image-prompt.txt` |
| Per-use-case values | `use_cases/<id>/identity.json` → `branding.heroPrompt` (+ `branding.palette.primary/accent` → `{PRIMARY_HEX}`/`{ACCENT_HEX}`) |
| Generator | `scripts/usecase/hero-image-prompt.sh <id>` (prints the prompt + placeholder→value table, saves `use_cases/<id>/branding/login-hero.prompt.txt`) |
| Example values (insurance, banking) | `scripts/lib/is-branding/README.md` |

`deploy-usecase.sh` / `switch-usecase.sh` already run `hero-image-prompt.sh <id> --check`, which logs the prompt
whenever the image is missing.

## Steps

1. **Use case exists with `branding.heroPrompt`** (insurance today):
   ```bash
   scripts/usecase/hero-image-prompt.sh <id>
   ```
   Give the user the prompt text in a fenced code block (ready to paste into ChatGPT), and the
   placeholder → value table if they ask what was substituted.
   The prompt must state the image size: **1536 × 1024 pixels (3:2 landscape)** — it comes from the template's
   first line; if you fill the template by hand, keep that line (don't drop or change the size).
2. **Use case has no pack yet, or no `heroPrompt`** (a new industry — skill `industry-usecase`) (e.g. "banking"): read the template and the README's
   example table, fill every placeholder with industry-appropriate values (banking values are in the README),
   and give the filled prompt plus the value table. Offer to add those values to the use case's
   `identity.json` `branding.heroPrompt` once the pack exists, so the script produces it from then on.
   Never leave a `{PLACEHOLDER}` unfilled. For a pack not scaffolded yet, save the values as
   `use_cases/<id>/branding/hero-prompt.json` (`new-usecase.py --hero-prompt` reads it).
3. Always end with the save instructions:
   - save the original as `use_cases/<id>/branding/login-hero.jpg` (or .png), landscape, ≥ 1536×1024;
   - make the embedded copy: `cwebp -q 50 -resize 1200 0 <original> -o use_cases/<id>/branding/login-hero.webp`
     and step down (`-q 40`, then `-q 38 -resize 1000 0`, …) until it is ≤ 28 KB — busy scenes compress worse
     (energy needed q 38 / 1000 px); `new-usecase.py` does this itself — and point `identity.json` `branding.heroImage.file` at it — IS 7.4 refuses login pages above ~50 KB;
   - zoom in first: if the generator drew text/numbers on the screen or holograms, ask it to remove them.

## Changing the prompt

- Wording for **all** use cases → edit the template.
- Wording for **one** use case → edit its `branding.heroPrompt` values (adding a new placeholder means
  adding it to every use case's `heroPrompt`; the script refuses to print with a missing value).
