---
name: mango-motion
description: >-
  Flutter motion design, Material 3 Expressive spring physics, micro-interactions,
  and Windows host window animations for MANGOnotes. Use when implementing or
  refining animations, transitions, swipe gestures, panels, or Quick Note motion.
---

# MANGOnotes Motion & Micro-Interactions Guide

Motion in MANGOnotes should feel **responsive, physical, and quiet** — inspired by Material 3 Expressive spring physics and Apple Notes / Things 3 tactile choreography, locked at 60/120fps.

## 1. Spring Physics & Timing Tokens

Prefer physics (`SpringDescription.withDampingRatio`) for gesture-driven and spatial UI, and snappy cubic curves (`Curves.easeOutCubic` enter / `Curves.easeInCubic` exit) for lightweight implicit transitions.

| Token | Physics (`SpringDescription.withDampingRatio`) | Fallback Duration / Curve | Usage |
|---|---|---|---|
| **Fast Spatial** | `ratio: 0.75, stiffness: 800, mass: 1` | `150ms`, `easeOutCubic` | Press scale, checkbox bounce, pin icon pop, chip select |
| **Default Spatial** | `ratio: 0.85, stiffness: 380, mass: 1` | `220ms`, `easeOutCubic` | Swipe action reveal, sidebar toggle, formatting panel, dialogs |
| **Slow Spatial** | `ratio: 0.88, stiffness: 220, mass: 1` | `280ms`, `easeOutCubic` | Mobile pane transitions (`Folders ↔ List ↔ Editor`), sheets |
| **Fast Effects** | `ratio: 1.0, stiffness: 3000, mass: 1` | `120ms`, `easeOut` | Hover tint, color shifts, subtle icon opacity |
| **Default Effects** | `ratio: 1.0, stiffness: 1600, mass: 1` | `180ms`, `easeOut` | Crossfades, empty-state fades, banner reveal |

## 2. Decision Matrix (Choose the Right Primitive)

- **Single-property state change** (hover bg, radius, opacity, chevron rotation): `AnimatedContainer`, `AnimatedOpacity`, `AnimatedRotation`, `TweenAnimationBuilder`.
- **Layout expand/collapse** (formatting panel, folder subtrees, collapsible heading sections): `AnimatedSize` + `AnimatedSwitcher` or `SizeTransition` + `FadeTransition` (clip smoothly, never pop abruptly).
- **Gesture-driven motion** (two-step swipe-to-reveal on note cards, bidirectional mobile pane swipes): explicit `AnimationController` driven by drag delta and settled with `SpringSimulation` (`controller.animateWith(sim)`), passing gesture velocity so release feels physical.
- **Dialogs & Sheets:** subtle scale (`0.96 -> 1.0`) + fade (`0.0 -> 1.0`) in `180-220ms` using `showGeneralDialog` or themed transitions; avoid heavy sluggish bounces (`> 320ms`).
- **Windows Quick Note open/collapse:** combine Win32 layered `Opacity` + vertical slide (`12-18px`) over `180ms` (`easeOutCubic`) on open and `140ms` (`easeInCubic`) on hide, preserving exact saved window bounds before hiding and after showing.

## 3. Two-Step Swipe Gesture Mechanics (Note List)

- **Swipe Left (reveal Move / Share / Delete):**
  1. First swipe left reveals and latches the rounded action tray open with spring snap.
  2. Continuing past deep-swipe threshold OR performing a **second swipe left** while latched triggers the trailing action (**Delete**).
- **Swipe Right (reveal Pin / Unpin):**
  1. First swipe right reveals and latches the **Pin** button open.
  2. Deep swipe OR **second swipe right** triggers **Pin / Unpin** immediately and springs back closed.
- Only one note tile may remain open at a time (use a shared controller/callback to close any previously open tile on new swipe, scroll, or outside tap).
- On Android, pair latch/threshold crossings with `HapticFeedback.selectionClick()` / `HapticFeedback.mediumImpact()`.

## 4. Performance & Accessibility Guardrails

1. **Always respect Reduced Motion:** check `MediaQuery.disableAnimationsOf(context)`; when `true`, shorten durations to `Duration.zero` (or instant state jump) without breaking completion callbacks.
2. **Zero Leaks:** every `AnimationController` MUST be disposed in `dispose()`; use `SingleTickerProviderStateMixin` / `TickerProviderStateMixin`.
3. **Avoid Rebuilding Heavy Trees:** pass static subtrees via `AnimatedBuilder.child` and prefer `Transform.translate` / `Transform.scale` / `Opacity` over animating layout constraints every frame.
4. **Repaint Boundaries:** isolate complex animated tiles and canvases with `RepaintBoundary` when scrolling lists.
5. **QA/Headless Safety:** keep animations bounded and finite (never infinite repeating tickers in idle screens that break `pumpAndSettle` or waste battery).
