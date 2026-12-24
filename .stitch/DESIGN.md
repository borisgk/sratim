---
name: "Sratim"
description: "Deep obsidian-night personal cinema and media server design system with glassmorphic surfaces, violet-indigo-sky accents, and unified Rubik typography."
---

# Design System: Sratim

Personal self-hosted cinema & media server web UI extracted from `src/web/style.css`, `src/web/templates/player.css`, and `src/web/templates/analytics.html`.

## 1. Visual Theme & Atmosphere

Deep obsidian-night cinema interface built for low-light living-room and desktop browsing. Translucent glassmorphic cards (`backdrop-filter: blur(8px–14px)`) float over a near-black void (`#030308`), accented by a violet-indigo-sky brand gradient (`#c084fc` → `#6366f1` → `#38bdf8`) and full-bleed masked poster/backdrop imagery. Uses unified **Rubik** (SIL OFL 1.1) for seamless Latin, Hebrew, and Cyrillic rendering.

## 2. Color Palette & Roles

### Primary Foundation
- **Obsidian Void (`#030308`)**: Primary page canvas background across catalog, details, admin, and login views.
- **Cinema Black (`#000000`)**: Pure black viewport background for the fullscreen HTML5 video player (`player.html`).
- **Deep Slate (`#0b0f19` / `#0d0d15`)**: Backdrop gradient fade-out floor, select dropdown menus, and contextual popovers (`rgba(13, 13, 21, 0.95)`).
- **Glass Surface (`rgba(255, 255, 255, 0.015)` to `0.04`)**: Translucent cards, modals, stat tiles, search bar, and pill tabs, bordered by `1px solid rgba(255, 255, 255, 0.05–0.08)`.

### Accent & Interactive
- **Violet Glow (`#c084fc` / `#a78bfa`)**: Brand display gradient start, primary Play CTA (`#a78bfa` fill with `#111827` dark ink, `#8b5cf6` hover), active borders, admin pill tint, and link highlights (`#c4b5fd`).
- **Indigo Pulse (`#6366f1` / `#818cf8`)**: Brand gradient midpoint, submit/CTA gradients (`135deg, #a78bfa → #6366f1`), focus rings (`rgba(99, 102, 241, 0.4)`), and card hover glow.
- **Sky Cyan (`#38bdf8` / `#0ea5e9`)**: Brand gradient end, active analytics filter pills (`#0ea5e9 → #6366f1`), bio expand links, external TMDb badges, and episodes icon accent.
- **Player Blue (`#3b82f6`)**: Video player seekbar fill and active Cast / Subtitles toggle buttons.

### Typography & Text Hierarchy
- **Pure White (`#ffffff`)**: Primary titles, hovered links, active tab labels, and player HUD controls.
- **Mist Gray (`#f3f4f6` / `#e5e7eb`)**: Body copy, card headings, movie titles, and metadata values.
- **Silver Muted (`#d1d5db`)**: Form labels, nav pill labels, biography copy, and dropdown items.
- **Slate Muted (`#9ca3af`)**: Subtitles, secondary metadata, table headers, episode overviews, and timestamps.
- **Dim Slate (`#6b7280`)**: Low-emphasis metadata keys and footer captions.

### Functional & Category States
- **Success / In-Library Emerald (`#34d399` / `#4ade80` / `#10b981`)**: Copied-link confirmation, toast notifications, "In Library" poster badge, and storage stat icons.
- **Warning / Unmatched Amber (`#f59e0b` / `#fbbf24` / `#fcd34d`)**: Unmatched media status badge, password reset action, and "Other" library icon.
- **Destructive / Error Rose (`#ef4444` / `#f87171` / `#fca5a5`)**: Logout hover, delete actions, and login/modal error banners (`rgba(239, 68, 68, 0.1)` fill, `0.2` border).
- **Category Accents (Admin Stat Icons)**: Movies (`#818cf8`), Shows (`#c084fc`), Episodes (`#38bdf8`), Directors (`#2dd4bf`), Actors (`#fb7185`), Users (`#f472b6`).
- **External Service Badges**: IMDb Yellow (`#f5c518` with `#000000` text) and TMDb Cyan (`#01b4e4` with `#ffffff` text).

```yaml
colors:
  obsidian: "#030308"
  cinema-black: "#000000"
  deep-slate: "#0b0f19"
  popover-slate: "#0d0d15"
  violet-glow: "#c084fc"
  primary: "#a78bfa"
  on-primary: "#111827"
  primary-hover: "#8b5cf6"
  indigo-pulse: "#6366f1"
  indigo-soft: "#818cf8"
  sky-cyan: "#38bdf8"
  sky-active: "#0ea5e9"
  player-blue: "#3b82f6"
  pure-white: "#ffffff"
  mist-gray: "#f3f4f6"
  mist-muted: "#e5e7eb"
  silver-muted: "#d1d5db"
  slate-muted: "#9ca3af"
  dim-slate: "#6b7280"
  emerald-success: "#34d399"
  amber-warning: "#f59e0b"
  rose-error: "#ef4444"
  cat-movies: "#818cf8"
  cat-shows: "#c084fc"
  cat-episodes: "#38bdf8"
  cat-other: "#fbbf24"
  dark:
    surface: "#030308"
    on-surface: "#f3f4f6"
    surface-container: "#0d0d15"
    on-surface-variant: "#9ca3af"
    primary: "#a78bfa"
    on-primary: "#111827"
    accent: "#c084fc"
    outline: "#374151"
```

## 3. Typography Rules

- **Rubik** (`300..800`, SIL OFL 1.1, self-hosted Latin, Latin-Ext, Hebrew, Cyrillic & Cyrillic-Ext subsets): Unified primary typeface across all display headings, section titles, card titles, body copy, navigation pills, forms, and tables.
  - Hero `h1`: `3.5rem` (`56px`), weight `800`, `-0.03em` tracking, violet-indigo-sky gradient clip.
  - Details Hero Title: `3rem` (`48px`), weight `700`, `1.1` line-height, soft drop shadow (`0 2px 10px rgba(0,0,0,0.5)`).
  - Person Title: `2.2rem` (`35px`), weight `700`, `-0.02em` tracking.
  - Section Headings: `1.35rem–1.6rem` (`22–26px`), weight `600–700`, `-0.01em` to `-0.02em` tracking.
  - Card / Episode Titles: `0.92rem–1.35rem` (`15–22px`), weight `450–600`, 2-line clamp.
  - Body / Overview: `0.95rem–1.1rem` (`15–18px`), weight `300–400`, `1.5–1.65` line-height.
  - Controls / Buttons / Nav Pills: `0.85rem–1rem`, weight `500–600`.
  - Uppercase Table Headers & Badges: `0.65rem–0.85rem`, weight `500–700`, `0.03em–0.05em` letter-spacing.
- **Tabular Numerals**: `font-variant-numeric: tabular-nums` on video player timestamps (`0.9rem`, weight `500`).

```yaml
typography:
  hero:
    fontFamily: "Rubik"
    fontSize: 56px
    fontWeight: 800
    lineHeight: 60px
    letterSpacing: -1.68px
  hero-mobile:
    fontFamily: "Rubik"
    fontSize: 32px
    fontWeight: 800
    lineHeight: 38px
    letterSpacing: -0.64px
  details-hero:
    fontFamily: "Rubik"
    fontSize: 48px
    fontWeight: 700
    lineHeight: 53px
    letterSpacing: -0.96px
  details-hero-mobile:
    fontFamily: "Rubik"
    fontSize: 32px
    fontWeight: 700
    lineHeight: 36px
    letterSpacing: -0.32px
  brand:
    fontFamily: "Rubik"
    fontSize: 32px
    fontWeight: 800
    lineHeight: 38px
    letterSpacing: -0.64px
  section:
    fontFamily: "Rubik"
    fontSize: 24px
    fontWeight: 700
    lineHeight: 30px
    letterSpacing: -0.48px
  card-title:
    fontFamily: "Rubik"
    fontSize: 18px
    fontWeight: 600
    lineHeight: 24px
    letterSpacing: -0.18px
  poster-title:
    fontFamily: "Rubik"
    fontSize: 15px
    fontWeight: 500
    lineHeight: 20px
    letterSpacing: 0px
  body-lg:
    fontFamily: "Rubik"
    fontSize: 17px
    fontWeight: 400
    lineHeight: 27px
    letterSpacing: 0px
  body-md:
    fontFamily: "Rubik"
    fontSize: 15px
    fontWeight: 400
    lineHeight: 23px
    letterSpacing: 0px
  label-md:
    fontFamily: "Rubik"
    fontSize: 14px
    fontWeight: 500
    lineHeight: 18px
    letterSpacing: 0px
  caption:
    fontFamily: "Rubik"
    fontSize: 12px
    fontWeight: 500
    lineHeight: 16px
    letterSpacing: 0.2px
```

## 4. Component Stylings

- **Navigation Pills (`.back-btn`, `.admin-btn`, `.logout-btn`, `.rescan-btn`)**: `20px` full pill radius, `10px 18px` padding, translucent `rgba(255,255,255,0.03)` (or tinted accent) fill, `1px` subtle border, `blur(8px)`, subtle glow on hover.
- **Primary & Secondary Buttons**:
  - Form Submit (`.submit-btn`): `14px` radius, `14px` padding, `linear-gradient(135deg, #a78bfa 0%, #6366f1 100%)`, lift `-2px` on hover.
  - Large Play CTA (`.play-btn-large`): `50px` pill radius, `16px 32px` padding, solid `#a78bfa` fill with `#111827` text; secondary Resume/Share pills use `rgba(255,255,255,0.08–0.1)` with `blur(10px)`.
  - Floating Action Button (`.fab`): `60x60px` circle, violet-indigo gradient, fixed bottom-right (`40px`), scale `1.1` on hover.
- **Poster Cards (`.movie-card`)**: `2:3` aspect ratio, `20px` radius, `1px solid rgba(255,255,255,0.05)`, full-bleed `object-fit: cover` poster, `4px` bottom watch-progress bar (`#c084fc → #6366f1`), `-6px` hover lift with indigo border/shadow glow; 2-line title below poster.
- **Episode Rows (`.episode-row`)**: Horizontal glass card (`20px` radius, `16px` padding, `24px` gap) pairing a `260px` `16:9` still thumbnail (`12px` radius) with title and 4-line overview; stacks vertically on mobile (`<= 768px`).
- **Glass Modals & Admin Cards (`.modal-card`, `.admin-card`, `.login-card`)**: `20–28px` radius, `24–48px` padding, `rgba(255,255,255,0.02)` or `rgba(18,18,28,0.95)` surface, `blur(10–12px)`, `0 25px 50px rgba(0,0,0,0.5)` shadow.
- **Search & Form Inputs**: `30px` pill radius for global search (`max-width: 500px`, `16px 24px 16px 52px` padding with left icon); `14px` radius for form fields; focus state adds `1px` indigo glow ring (`rgba(99, 102, 241, 0.4)`).
- **Video Player HUD (`player.css`)**: Full-bleed `#000` canvas, bottom gradient scrim (`rgba(0,0,0,0.88) → transparent`), `40x40px` circular frosted glass icon buttons (`rgba(255,255,255,0.12)`, `blur(8px)`), `6px` (`8px` hover) `#3b82f6` seekbar, floating `rgba(24,24,27,0.95)` track menus, and centered dark-translucent subtitle overlay.

## 5. Layout Principles

- **Container & Rhythm**: Full-width main canvas next to the `264px` sticky left sidebar on Home (`max-width: none`, `36px 44px` padding); centered `1200px` (`1280px` on Analytics) column on detail/admin views, with `40–50px` section spacing and `16–30px` gutters on a `4px`/`8px` spacing scale.
- **Grids & Rows**:
  - Library cards: `repeat(auto-fill, minmax(260px, 1fr))` on Home (`22px` gap); `repeat(auto-fill, minmax(320px, 1fr))` (`30px` gap) in standalone views.
  - Poster grids (Library views): `repeat(auto-fill, minmax(180px, 1fr))`, `24px 20px` gap.
  - Horizontal single-row carousels (Home Continue Watching / Recently Added): full-width `flex-nowrap` scrollable row with `175px` (`145px` mobile) `2:3` poster items, `18px` gap, scroll-snap, and `36×36px` circular frosted Prev/Next controls in each section header.
  - Cast grid: `5` columns desktop → `4` (`<= 1100px`) → `3` (`<= 850px`) → `2` (`<= 550px`), `110px` circular avatars (`90px` mobile).
  - Admin & Analytics: 2-column chart/management grids collapsing to 1 column at `<= 1024px` / `<= 900px`.
- **Responsive Breakpoints**: `1100px`, `1024px`, `900px`, `850px`, `768px` (details hero & episode rows stack), `640px` (season tabs scroll left-aligned), `600px` (person header & footer stack), `550px`.

```yaml
spacing:
  xs: 4px
  sm: 8px
  md: 16px
  lg: 24px
  xl: 32px
  2xl: 48px
rounded:
  inner: 12px
  card: 20px
  pill: 20px
  modal: 24px
  search: 30px
  cta: 50px
  full: 9999px
motion:
  state-change:
    duration: 150ms
    delay: 0ms
    timingFunction: ease-out
  surface-enter:
    duration: 220ms
    delay: 0ms
    timingFunction: cubic-bezier(0.2, 0, 0, 1)
  surface-exit:
    duration: 150ms
    delay: 0ms
    timingFunction: cubic-bezier(0.3, 0, 1, 1)
```

## 6. Design System Notes for Stitch Generation

- **Atmosphere keywords**: Dark obsidian cinema UI (`#030308`), frosted dark glassmorphism, violet-indigo-sky brand gradient (`#c084fc` → `#6366f1` → `#38bdf8`), full-bleed masked movie backdrops, crisp unified `Rubik` typography with full Latin, Hebrew, and Cyrillic support.
- **Component prompts**:
  - *Catalog & Library*: Obsidian `#030308` canvas with a `1200px` container, centered `500px` frosted pill search bar, horizontal `170px` `2:3` poster rows with `4px` violet-indigo bottom progress bars, and `20px`-rounded hover-lifting poster cards.
  - *Movie / Show Details*: Full-bleed masked backdrop fading into `#0b0f19`, `300px` `2:3` poster beside `48px` Rubik title, solid `#a78bfa` pill Play button with dark `#111827` label, frosted Resume/Share pills, `5`-column circular `110px` cast grid, and `16:9` glass episode rows.
  - *Player & Admin*: Full-bleed `#000` player with bottom gradient scrim, `40px` circular frosted glass icon buttons, `#3b82f6` seekbar, and glassmorphic `20px`-rounded admin/analytics cards with color-coded `48px` icon tiles.

## Components

Component implementations live as individual HTML sticker sheet files in
`components/`. Each file contains the canonical, styled HTML components with
`<!-- COMPONENT: name -->` comment markers. Read each file before use.

- **Button** → `@components/button.html` — `button-primary`, `button-icon`, `button-with-icon`
- **Card** → `@components/card.html` — `card-elevated`, `card-action`, `card-interactive`, `card-interactive-2`
- **Typography** → `@components/typography.html` — `typography-display`, `typography-body`, `typography-label`
