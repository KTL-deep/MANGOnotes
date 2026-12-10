---
name: mango-iconography
description: >-
  Unified modern rounded iconography standard for MANGOnotes. Use when adding,
  replacing, or auditing icons across sidebar, toolbars, menus, editor controls,
  swipe trays, or empty states.
---

# MANGOnotes Unified Iconography Standard

Replace inconsistent mixtures of sharp Material 2 glyphs, outlined vs filled mismatches, and ad-hoc custom painters with one **cohesive, modern, rounded-stroke icon system**.

## 1. Visual Grammar

- **Grid & Geometry:** All custom vector glyphs live on a `24 x 24` logical viewBox with `2px` optical padding (`20 x 20` active area).
- **Unified Stroke:**
  - `strokeWidth`: `(size * 0.082).clamp(1.45, 2.0)` (~`1.65px` at `20px`, ~`1.8px` at `22px`).
  - `strokeCap = StrokeCap.round`
  - `strokeJoin = StrokeJoin.round`
  - Prefer soft corner radii (`2.5 - 3.5` in 24px space) over sharp `90deg` corners.
- **Built-in Fallback Icons:** Whenever using Flutter's built-in icons, **strictly use `Icons.*_rounded`** (never mix sharp `Icons.*` with `_outlined` and `_rounded` in the same bar).
- **State Transitions (Active vs Inactive):**
  - Inactive: neutral `colorScheme.onSurfaceVariant` (stroke / outlined feel).
  - Active / Selected (pinned, locked, active format button, selected tab): `colorScheme.primary` with subtle filled accent or rounded tinted pill background (`primary.withValues(alpha: 0.14)`).

## 2. Centralized Icon Registry (`lib/ui/icons.dart`)

- Define a single canonical registry (`AppIcons` / `AppGlyph` + `AppIcon`) in `lib/ui/icons.dart` for all core workspace concepts:
  - **Navigation & Chrome:** sidebar, compose/new-note, back, forward, more (`⋮`), search, settings, fullscreen, exit-fullscreen, popout, quick-note.
  - **Folders & Views:** all-notes, folder, smart-folder, pinned, recent, attachments, checklist, trash, imported, tag.
  - **Actions:** pin/unpin, move-folder, share/export, duplicate, copy, lock/unlock, delete, restore, rename, group-by, sort, select-multiple, check-connection.
  - **Editor:** format-Aa, table, image, attach, draw, link, divider, quote, undo, redo, list-bullet, list-number, list-dash, checklist.
- Do not scatter arbitrary raw `Icons.*` across `main.dart` / `editor.dart` when a semantic entry belongs in `AppIcons`.

## 3. Optical Sizing & Touch Targets

| Context | Icon Size | Minimum Hit Target |
|---|---|---|
| Inline metadata / breadcrumbs | `14 - 16 px` | — |
| Desktop toolbar / menu items | `18 - 19 px` | `34 x 34 px` |
| Sidebar rows (desktop / mobile) | `18 px` / `21 px` | `36 px` / `48 px` height |
| Mobile toolbar & swipe actions | `20 - 22 px` | `44 x 44 dp` (preferred `48 x 48 dp`) |
| Empty state illustration icons | `40 - 48 px` | — |

## 4. Offline & Cross-Platform Safety

- Remember `build-windows.ps1` compiles offline using `MaterialIcons-Regular.otf` + `FontManifest.json`.
- Using **CustomPaint vector glyphs (`AppIcon`) + `Icons.*_rounded`** guarantees crisp rendering on Windows and Android with zero external font asset failures or missing glyph boxes.

## 5. Audit Checklist

1. Zero raw sharp `Icons.*` left in primary chrome (top bars, sidebar, editor toolbar, swipe actions, menus).
2. All icon buttons in the same bar share identical visual size and vertical alignment.
3. Every interactive icon button has a localized `tooltip` (with shortcut hint on desktop where applicable).
