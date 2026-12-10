---
name: mango-rounded-ui
description: >-
  Modern rounded native Flutter UI design system for MANGOnotes across Windows,
  Android phones, and Android tablets. Use when designing, refactoring, or styling
  screens, panels, cards, dialogs, toolbars, settings, or theme tokens.
---

# MANGOnotes Modern Rounded UI Design System

Craft a calm, contemporary, tactile note-taking interface blending **Apple Notes / Things 3 / Bear** editorial clarity with **Material 3 Expressive** rounded geometry and crisp neutral tonal layering.

## 1. Neutral Surface & Color Discipline

Never allow `ColorScheme.fromSeed` accent hues (especially Amber/Yellow) to tint neutral surfaces, dialogs, popups, or settings panels.

- **Light Theme Surfaces:**
  - `surface` (editor canvas, cards, dialogs, menus): `#FFFFFF`
  - `surfaceContainerLowest`: `#FFFFFF`
  - `surfaceContainerLow` (sidebar, secondary rails): `#F5F5F7`
  - `surfaceContainer` (search fields, chips, subtle hover): `#ECECF0`
  - `surfaceContainerHigh` (dialogs, popovers, sheets): `#FFFFFF`
  - `surfaceContainerHighest` (pressed states, active pills): `#E4E4EA`
  - `surfaceTint`: `Colors.transparent` (explicitly disabled on dialogs, menus, cards, sheets)
- **Dark Theme Surfaces:**
  - `surface` (editor canvas, dialogs, menus): `#18181B`
  - `surfaceContainerLowest`: `#111113`
  - `surfaceContainerLow` (sidebar, rails): `#141417`
  - `surfaceContainer` (search fields, chips): `#242428`
  - `surfaceContainerHigh` (dialogs, popovers, sheets): `#1E1E22`
  - `surfaceContainerHighest`: `#2C2C32`
  - `surfaceTint`: `Colors.transparent`
- **Accent Usage:** Reserve `colorScheme.primary` strictly for active states, primary CTAs, links, pin indicators, and subtle selected-row tint (`primary.withValues(alpha: 0.13)` in light / `0.18` in dark). Never wash whole panels or dialogs in accent tint.

## 2. Unified Radius Scale (No "Boxy" Chrome)

Use continuous-feel, generous corner radii everywhere; avoid sharp `4-8px` edges:

| Token | Value | Usage |
|---|---|---|
| `radiusXs` | `10.0` | Small badges, inline chips, checkboxes, compact hover tiles |
| `radiusSm` | `12.0` | Sidebar rows, compact menu items, icon button hover boxes, table cells |
| `radiusMd` | `14.0` | Text fields, search bar, note cards, image blocks, attachment rows, popups |
| `radiusLg` | `18.0` | Grouped list containers, link preview cards, formatting bar, quote blocks |
| `radiusXl` | `24.0` | Dialogs, Settings modal, bottom sheets (top corners), floating panels |
| `radiusPill` | `999.0` | Tag pills, filter chips, segmented switches, search bar (mobile), primary pills |

- Prefer soft `1px` borders (`outlineVariant.withValues(alpha: 0.45)`) over harsh opaque dividers.
- Inset cards and sidebar items with horizontal margin (`8-12px` desktop, `14-16px` mobile) so active/hover highlights read as floating rounded pills instead of edge-to-edge rectangles.

## 3. Clean & Minimalist Chrome

- **Top Bars:** Keep top headers calm and uncluttered. Surface at most 2-3 high-frequency actions directly (sidebar toggle / back, primary compose, and overflow `⋮`). Group secondary actions (fullscreen, pop-out window, pin, move, lock, export, duplicate, delete, multi-select, toolbar customization) into well-structured `⋮` menus with icons and shortcut hints.
- **Hierarchy & Whitespace:**
  - Generous editor padding (`20-24px` phone, `36-44px` desktop/tablet) with comfortable reading width.
  - Clear typographic contrast: large bold folder/note titles (`26-32px`, `w700`, `-0.6` tracking), crisp section labels (`13px`, `w600`, `onSurfaceVariant`), readable body (`16-17px`, line height `1.45-1.5`).

## 4. Responsive Breakpoints (Windows + Android Phone + Tablet)

- `< 600 dp` (**Phone**): single-pane navigation (`Folders ↔ List ↔ Editor`) with bidirectional swipe + generous touch targets (`>= 44-48 dp`), bottom sheets instead of cramped desktop dialogs where appropriate.
- `600 - 899 dp` (**Tablet Portrait / Compact Window**): 2-pane split (List + Editor) with toggleable/drawer Sidebar.
- `>= 900 dp` (**Desktop / Tablet Landscape**): 3-pane workspace (Sidebar + Note List + Editor) with draggable split dividers, hover feedback, and keyboard shortcuts — do not lock desktop-grade 3-pane layout behind `Platform.isWindows`.

## 5. Verification Checklist

Before finishing any UI change:
1. Verify Light and Dark themes with **Amber** accent: Settings, dialogs, and popup menus have strictly neutral white/dark backgrounds (zero yellow tint).
2. Confirm no sharp (`< 10px`) buttons, dialogs, cards, or search boxes remain.
3. Confirm header bars are clean and uncluttered across phone, tablet, and desktop widths.
4. Run `dart analyze lib test` and native Windows checks.
