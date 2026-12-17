# Lelvo Full App Redesign Plan (1.5.0 — "Studio Craft")

Goal: Transform Lelvo from "functional but looks AI/vibe-coded" into a calm, unmistakably handcrafted, first-party-quality app across **iPhone, Mac, and Android** — using **100% free** tools, open-source agent skills, and native platform craft (zero new app dependencies, 100% compliant with `AGENTS.md`).

> **Tracking:** Every session reads [`docs/redesign/PROGRESS.md`](PROGRESS.md) first, claims a task, captures Before/After screenshots, and updates `PROGRESS.md` before ending.

---

## 1. Diagnosis — Why the current UI reads as "vibe-coded"

Based on the current iOS 26 Backup screenshot and codebase audit (`Shared/Views/Backup/BackupDashboardView.swift`, `Shared/Views/Onboarding/OnboardingView.swift`, `Shared/Views/Settings/SettingsView.swift`, `Shared/Support/DesignSystem.swift`):

1. **Broken button alignment (`BackupDashboardView`):** `"Back up now"` is visibly shifted off-center to the right inside the full-width purple pill because `Label("Back up now", systemImage: ...)` inside a SwiftUI `List` row with `.buttonStyle(.borderedProminent)` has its leading icon clipped/invisible while still reserving width.
2. **Duplicate iconography:** The Backup hero stacks the large purple `CatchingMark` cloud right above a second gray `icloud.slash` icon next to `"51 items not in the cloud"`.
3. **Classic "AI dark-mode SaaS dashboard" look:**
   - Bright lavender/violet (`#9B7BFF`) tinted everywhere (toolbar buttons, pill button, toggle, tab icon, hero mark) on pure black + dark charcoal cards.
   - Thin `0.75pt` gray-stroked `MetricTile` KPI boxes (`903 On this iPhone`, `871 Backed up`, `19 Only in cloud`, `0 Waiting`) eating half the screen and pushing `Failed` and `Tools` below the floating tab bar.
   - Confusing numbers (`903` on iPhone, `871` backed up, `19` only in cloud, `0` waiting, yet hero says `51 items not in the cloud`).
4. **Premature controls:** `Keep iPhone awake` occupies a full-width card right in the middle of the screen even when no backup is running.
5. **Stacked promo banners & `sparkles` icons:** `BackgroundRefreshCard`, `AutomationOfferCard`, and `"New to Lelvo? How backup works"` (with `sparkles`) stack at the top of Backup; `sparkles` repeats in Settings (`Lelvo Pro`, `How backup works`).
6. **Templated Onboarding:** Every step in `OnboardingView.swift` repeats the exact same formula: `64×64` tinted SF Symbol squircle + `32pt bold` title + gray subtitle + tinted rounded-border warning box (`0.1` fill + `1pt` stroke) + bottom capsule button.

---

## 2. Free Design Stack (Same Quality as Paid Mobbin / Agencies)

Everything below is **free** and works directly with Claude Code / Antigravity / Cursor:

### A. Free Mobbin Alternatives (Real Production App References)
- **Lazyweb** (free, no login required, includes a free MCP server) — real iOS/Android screens and full user flows.
- **VP0** (free iOS design library + free MCP server) — structured, AI-readable native iOS screen references built specifically for coding agents.
- **Screenlane** (free) — curated mobile UI screens filterable by screen type (Onboarding, Settings, Dashboard, Empty states).
- **UX Archive** (free) — compares complete multi-step flows (onboarding, sign-in, permissions) across top apps.
- **Banani AI** (free tier) & **Refero** (free tier) — real-product UI search by component and flow.
- **Official Apple Design Resources (Figma, free)** — exact iOS 26 / Liquid Glass & macOS 15 native metrics, typography, and spacing specs.
- **Official Material 3 Design Kit (Figma, free)** — exact Android M3 spacing, tonal elevation, and typography.

### B. Free Open-Source Agent Skills for Native iOS/SwiftUI Craft
Install locally in `.agents/skills/` or global Claude skills (kept local per `AGENTS.md`):
- **`heyimjames/ios-design-skills`** — SwiftUI design-engineering skills focused on the "final 5% of visual polish" (alignment, spacing, haptics, photo workflows, Live Activities).
- **`twostraws/Swift-Agent-Skills`** — community-curated Swift & SwiftUI skills enforcing modern native APIs and layout patterns.
- **`dickwu/apple-design-skill`** — Apple HIG design reviewer/auditor that flags non-native or template-looking layouts.
- **`wshobson/agents` (`mobile-ios-design`)** — Apple HIG Clarity/Deference/Depth, semantic colors, Dynamic Type, and native stack/grid hierarchy.

### C. Prior Art to Study (What "Company-Developed" Photo Apps Actually Do)
- **Apple Photos & iCloud Backup:** Neutral surfaces (zero colored borders on cards), system monochrome chrome, accent color reserved strictly for the *single* primary action on screen. Status is one calm sentence + one clean progress bar — never a 4-box KPI dashboard.
- **Ente Photos:** Quiet typography, high contrast, calm trust-first copy, zero `sparkles` or SaaS badges, clear single-column hierarchy in Backup and Settings.
- **Things 3 / Flighty / Halide:** Obsessive optical alignment, generous whitespace, deliberate typography scale, crisp custom illustrations/previews in onboarding instead of generic SF Symbol boxes.
- **Proton Drive:** Clean storage bar, clear device-vs-cloud separation, understated security/encryption UI without alarming orange-bordered boxes everywhere.

---

## 3. Core Visual Rules (The Anti-"Vibe-Coded" Contract)

Every redesigned screen must pass these 8 rules before being marked done:

1. **One accent moment per screen:** Reserve brand violet (`DS.ColorToken.brand`) for the primary CTA or active tab — never tint every toolbar icon, badge, and card with it. Toolbar icons use `.primary` / `.secondary`.
2. **Zero `sparkles` icons anywhere** unless literally referring to Apple-style photo Memories (and even there, prefer `photo.on.rectangle` / `clock`).
3. **No hairline-stroked dark KPI cards:** Use native grouped `List`/`Form` inset surfaces on iOS (`secondarySystemGroupedBackground`) with zero artificial `.strokeBorder(...)` outlines.
4. **Optical alignment verified on real screenshots:** Every button (`HStack` inside `Button`, never raw `Label` inside `.borderedProminent` in a `List`), icon, and baseline checked visually in Light + Dark mode.
5. **Progressive disclosure:** Hide controls that do nothing right now (e.g. `Keep iPhone awake` appears only when a backup is actively running or paused mid-run).
6. **At most ONE contextual banner per screen:** Never stack 2–3 nudge/explainer cards above the primary content.
7. **Calm, scannable copy:** Trim verbose multi-line subtitles on Settings rows; let row titles + right-aligned values do the work like Apple Settings.
8. **Native per platform:** iOS follows iOS 26 Liquid Glass & Apple Photos/Settings; macOS follows native macOS Settings/Photos; Android follows native Material 3 (never porting iOS patterns).

---

## 4. Phased Redesign Roadmap (Phase 0 → Phase 6)

### Phase 0 — Tooling, Free Skills & Before Baseline
- [ ] **0.1** Install free iOS/SwiftUI HIG skills locally (`.agents/skills/` or user global skills, never committed per `AGENTS.md`).
- [ ] **0.2** Collect 2–3 reference screenshots per target screen (Backup, Onboarding, Settings, Collections) from Apple Photos, iCloud, Ente, and free galleries (Lazyweb / VP0 / Screenlane) into `docs/redesign/references/` (or link notes in `docs/redesign/PRIOR_ART.md`).
- [ ] **0.3** Capture **Before** screenshots on iPhone Simulator / real iPhone (Light + Dark) for: Onboarding (Welcome, Storage Chooser, Library/Passphrase), Backup (idle, pending, running, complete), Settings (root + Backup options + Storage), Photos tab, Collections, Viewer.

### Phase 1 — Design System & Surface Restraint (`DS`)
- [ ] **1.1** Audit `Shared/Support/DesignSystem.swift` and `iOS/Resources/Assets.xcassets/AccentColor.colorset`:
  - Keep brand violet as the intentional brand accent, but refine dark-mode saturation/contrast so it feels refined (not neon SaaS purple) and stop over-applying it to chrome/toolbars.
  - Create a rock-solid `PrimaryActionButton` (centered `HStack` with optional symbol, proper iOS 26 capsule/rounded shape, guaranteed optical centering inside `List` and `ScrollView`).
  - Remove artificial borders from `SurfaceCard` / `MetricTile` on iOS; use native grouped inset backgrounds.
- [ ] **1.2** Audit `Shared/Views/Settings/SettingsParts.swift` (`ToolLabel`, `AccountCard`): tighten icon container sizing (standard iOS 28–30pt rounded-rect or clean monochrome glyph), refine typography spacing, remove visual noise.

### Phase 2 — Backup Tab Redesign (`BackupDashboardView.swift`) — *Highest Impact*
- [ ] **2.1** Fix hero card (`statusHeader`):
  - Single clear focal graphic (no duplicate `CatchingMark` + `icloud.slash` icon stack).
  - Crisp title + concise 1-line subtitle + optically centered `PrimaryActionButton` (`Back up now` / `Pause` / `Resume`).
  - Clear, non-contradictory counts (explain or unify `onDevice` / `backedUp` / `notQueued` so users never see "903 on iPhone, 871 backed up, 51 not in cloud" without understanding why).
- [ ] **2.2** Replace the 2×2 `MetricTile` KPI grid with a compact, native **Library summary** (e.g., clean horizontal 3-stat bar or native grouped rows with crisp numbers and a single storage bar) so `Failed` and `Tools` are immediately reachable without scrolling past giant cards.
- [ ] **2.3** Declutter top banners & controls:
  - Enforce **max 1 contextual banner** at a time (priority order: Limited access → Background Refresh warning → Automation offer → How backup works).
  - Move `Keep iPhone awake` to show **only while actively running** (or inside active upload controls), not as a permanent standalone card when idle.
  - Neutralize toolbar `?` and `⚙︎` icon tint to `.primary` instead of bright violet.
- [ ] **2.4** Verify idle, pending, running, paused, failed, and complete states in Light + Dark + Large Dynamic Type.

### Phase 3 — Onboarding & Storage Chooser Redesign (`OnboardingView.swift`, `TurnOnBackup.swift`)
- [ ] **3.1** Redesign the Welcome / Intro pages:
  - Replace generic SF Symbol squircles with clean, high-craft product visual previews (crisp framed timeline/backup mockups or bespoke minimal vector illustrations) and refined editorial typography.
- [ ] **3.2** Redesign Storage Chooser (Telegram vs Google Drive):
  - Clean, balanced native cards with clear hierarchy, subtle selection state, no noisy borders, tidy legal footer.
- [ ] **3.3** Redesign Sign-in, Library & Passphrase steps:
  - Remove the heavy orange-bordered box in `PassphraseSetup.warning`; replace with a calm, high-trust native callout + clean acknowledgment toggle.
  - Ensure consistent vertical rhythm, keyboard-safe bottom button, and zero template feel across every step.

### Phase 4 — Settings & Sub-screens Polish (`SettingsView.swift`, `EncryptionSettingsView.swift`, `MemoriesSettingsView.swift`)
- [ ] **4.1** Root `SettingsView`:
  - Remove `sparkles` icons (`Lelvo Pro`, `How backup works`).
  - Tighten `AccountCard` (cleaner avatar/badge alignment, Apple ID-style top card).
  - Trim verbose row subtitles so rows scan cleanly like native Apple Settings.
- [ ] **4.2** `BackupOptionsView` & `MoreBackupOptionsView`:
  - Keep the clean labeled `Back up` row picker; refine section footers to 1 short sentence each.
- [ ] **4.3** `StorageSettingsView`:
  - Polish the media-type storage breakdown bar (matching Apple iPhone Storage aesthetic: crisp segmented bar, clean legend, clear cache actions).

### Phase 5 — Photos Timeline, Collections, Search & Viewer Final 5% Craft
- [ ] **5.1** Photos timeline: verify header spacing, `Backing up · X of Y` pill restraint, corner cloud badges (subtle, never noisy), and iOS 26 Liquid Glass tab bar clearance.
- [ ] **5.2** Collections & Search: audit alignment, pinned collection tiles, empty states, and `AlbumHeaderView` typography.
- [ ] **5.3** Photo Viewer: verify top/bottom chrome spacing, centered date bar, info sheet, and smooth gesture transitions.

### Phase 6 — Cross-Platform Parity (macOS + Android) & Release Verification (`1.5.0`)
- [ ] **6.1** **macOS (`MacBackupView.swift`, `MacSettingsView.swift`):** Apply the same restraint, aligned buttons, and clean summary hierarchy in native macOS style.
- [ ] **6.2** **Android (`BackupScreen`, `SettingsScreen`, `IntroScreen`, `DesignTokens.kt`):** Apply equivalent Material 3 craft (tonal surfaces, clean typography, no cluttered KPI boxes, no `sparkles`, aligned CTAs).
- [ ] **6.3** Full **Before vs. After** screenshot review across Light Mode, Dark Mode, Dynamic Type (Accessibility XL), VoiceOver, and real device testing.
- [ ] **6.4** Run `Scripts/build.sh test`, `Scripts/build.sh ios`, `Scripts/build.sh mac`, Android Gradle checks, and prepare **1.5.0** release PR + App Store archive.
