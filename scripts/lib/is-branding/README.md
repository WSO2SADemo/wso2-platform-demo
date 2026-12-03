# Login-page branding assets per use case

`use_cases/<id>/branding/login-hero.jpg` is the hero image of the use case's IS login page
(landscape, >= 1536x1024, no text in it); the page embeds a ~27 KB WebP of it (`login-hero.webp`, see below). When it is missing, `deploy-usecase.sh` (and so every switch)
logs a ready-to-use image-generation prompt: `hero-image-prompt.txt` filled with the use case's
`identity.json` → `branding.heroPrompt` values and `branding.palette` colours
(`scripts/usecase/hero-image-prompt.sh <id>` prints it any time). The page falls back to
`branding.heroImage.fallbackUrl`, or a gradient in the palette colours.

## Placeholders

| Placeholder | insurance | banking (example) |
|---|---|---|
| `{INDUSTRY}` | health and life insurance | retail banking |
| `{BRAND_NAME}` | HealthGuard | Northwind Bank |
| `{FOREGROUND}` | a person's hands typing on a laptop | a person's hands holding a smartphone, with a laptop slightly out of focus behind it |
| `{SETTING}` | a warm, softly lit home desk (wooden table, blurred window light in the background) | a bright, modern home desk (light wood, a coffee cup, soft daylight from a window) |
| `{DEVICE}` | laptop | phone |
| `{ICONS}` | a large shield with a check mark, a person/profile icon, a document icon and small gear icons | a bank card, a padlock, a rising bar chart and a shield with a check mark |
| `{PRIMARY_NAME}` / `{PRIMARY_HEX}` | deep emerald green / `#064e3b` | deep navy / `#1e3a8a` |
| `{ACCENT_NAME}` / `{ACCENT_HEX}` | fresh green / `#10b981` | bright blue / `#3b82f6` |
| `{MOOD}` | reassuring, modern and trustworthy | secure, modern and effortless |
| `{AVOID}` | clinical | flashy or corporate-cold |
| `{NO_TEXT_ON}` | the holograms or the screen | the holograms, the card or the screens |
| `{EXTRA_BANS}` | *(empty)* | `no card numbers, ` |

`{PRIMARY_HEX}` / `{ACCENT_HEX}` are taken from `branding.palette`, so the image matches the page's
gradient and buttons. Banking palette: primary `#1e3a8a`, accent `#3b82f6`, light `#dbeafe`, tint `#eff6ff`.

## Login page template (`login-page/` + `build-login-branding.py`)

One layout for every use case's IS login page (left: logo, tagline, login form; right: hero image with a
headline, then a "register" and a "support" card). `setup-is-identity-resources.sh` builds the payload with
`build-login-branding.py <identity.json> [--org <key>] [--name <uuid>] [--hero auto|file|url|none]` and applies
it to `branding.apps` and (with `--org`) to each B2B organization.

| Template file | Placeholders, from `identity.json` |
|---|---|
| `login-page/layout.html` | `branding.page`: `{{TAGLINE}}`, `{{HERO_ALT}}`, `{{HERO_TITLE}}`, `{{HERO_TEXT}}`, `{{REGISTER_TITLE/TEXT/BUTTON}}`, `{{SUPPORT_TITLE/TEXT/EMAIL/BUTTON}}` |
| `login-page/layout.css` | `branding.palette`: `{{PRIMARY}}`, `{{ACCENT}}`, `{{LIGHT}}`, `{{TINT}}`, `{{ON_HERO}}` (`onHero`, default = light), `{{PRIMARY_RGB}}`; `{{FONT}}` (`page.font`); `{{HERO_LAYER}}` |
| `login-page/layout.js` | `{{CHAT_WIDGET_JS}}` = `chat-tawkto.js` when `page.chatWidget.tawkTo` is set, else nothing |

- **Hero image:** `branding.heroImage.file` is embedded as a `data:` URI, so the page needs no external host.
  **IS 7.4 caps a branding preference at ~50 KB** (measured 2026-11-20: 48.9 KB saved; 61 KB and larger got HTTP 500
  `BPM-65004`, and a burst of those left IS unresponsive until Kubernetes restarted it), so the embedded file is a
  small WebP — `cwebp -q 50 -resize 1200 0 login-hero.png -o login-hero.webp` (~27 KB, page ~43 KB; busy scenes need less — energy: `-q 38 -resize 1000 0`, ≤ 28 KB is the target). Keep the
  full-size original next to it (`login-hero.jpg`). If a page would exceed 48 KB the builder warns and uses
  `heroImage.fallbackUrl` (else only the palette gradient) instead.
- **B2B orgs:** the same page in the org's `b2b.organizations[].palette`, with `branding.page.org` overriding
  `displayName`, `siteTitle`, `tagline`, `registerText` (`{name}` = the org name).
- **Theme** (IS's own colours for the form): primary/accent/tint/light of the same palette.
- Proven 2026-11-20: insurance's app payload is byte-identical (with `--hero url`) to the hand-written one it
  replaced; org payloads differ only in the theme background/outline, which now use the org palette instead of
  insurance green.
