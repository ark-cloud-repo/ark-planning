# Ark Design System — Oxide + Linear High-Density Dark UI

## 1. Visual Philosophy
Ark's interface is an engineered precision instrument inspired by Oxide Computer Console and Linear. It is **Dark Mode Only**, ultra-dense, zero-fluff, and completely flat.
- **No drop shadows** (`box-shadow: none`). Hierarchy is communicated exclusively through surface contrast and crisp `1px solid` borders.
- **No decorative gradients, glassmorphism, or marketing cards.**
- **Zero Green Policy:** Green/emerald/lime hues are strictly prohibited across brand accents, active navigation, status pills, charts, terminal prompts, and diff additions.
- **Zero visual ambiguity** between human labels and technical telemetry.

---

## 2. Color Tokens

### Surfaces & Borders
- `--bg-canvas`: `#09090b` (`zinc-950`) — Primary application canvas & topology background
- `--bg-surface`: `#18181b` (`zinc-900`) — Panels, sidebar, table surfaces, inspector, modals
- `--bg-elevated`: `#1f1f23` — Hover rows, active navigation items, floating console titlebar
- `--border-subtle`: `#27272a` (`zinc-800`) — Mandatory `1px solid` structural dividers
- `--border-strong`: `#3f3f46` (`zinc-700`) — Focused inputs, active selection outlines

### Text Hierarchy
- `--text-primary`: `#fafafa` (`zinc-50`) — Primary headings, resource names, active labels
- `--text-secondary`: `#a1a1aa` (`zinc-400`) — Column headers, metadata labels, secondary copy
- `--text-muted`: `#71717a` (`zinc-500`) — Placeholders, disabled controls, subtle timestamps

### Semantic Status & Action Colors
- `--accent-primary`: `#8b5cf6` (`violet-500`) — Primary CTA (`+ Create Workload`, `Confirm & Start Upgrade`), active navigation indicator, topology selected outlines/lines
- `--accent-hover`: `#a78bfa` (`violet-400`) — Interactive links, active telemetry highlights, focus borders
- `--status-running`: `#38bdf8` (`sky-400`) — `Running`, `Synced`, `Healthy`, `Passed`
- `--status-reconciling`: `#fbbf24` (`amber-400`) — `Reconciling`, `Dry-Run`, `Provisioning`, `Single-Node Warning`
- `--status-migrating`: `#e879f9` (`fuchsia-400`) — `Live Migrating`, `Block Streaming`
- `--status-failed`: `#f43f5e` (`rose-500`) — `Failed`, `Auto-Reverted`, `Destructive Action`
- `--action-add`: `#38bdf8` subtle tint (`rgba(56, 189, 248, 0.12)`) — Created / Attached action cards (`Create VM`, `Add NIC`, `Create Network`)
- `--action-modify`: `#8b5cf6` subtle tint (`rgba(139, 92, 246, 0.12)`) — Modified specs / Attached Floating IP / Routing updates
- `--action-remove`: `#f43f5e` subtle tint (`rgba(244, 63, 94, 0.14)`) — Detached / Deleted / Auto-Reverted / Rollback impact preview

---

## 3. Typography Rules (Strict Enforcement)

1. **UI Labels & Copy (`Inter` / `Pretendard`):**
   - Tight letter-spacing (`-0.01em`), crisp weights (`400`, `500`, `600`).
   - Dense control sizing: `12px`–`13px` body/table labels, `11px` uppercase tracked section headers (`[CORE]`, `[EXTENSIONS]`).
2. **Technical Data (`JetBrains Mono` — 100% Mandatory):**
   - **Every** IP address, CIDR block, MAC address, VLAN ID, Revision ID, UUID, CPU/RAM/Disk capacity, structured action delta value, Node Role tag, and Console output MUST render in `JetBrains Mono` with `font-variant-numeric: tabular-nums`.

---

## 4. Layout & Component Geometry

- **Corner Radius:** Strict `4px` (`ROUND_FOUR`) on buttons, inputs, badges, cards, and modals. Pill status dots `9999px` (`6px` diameter dot).
- **Shell Dimensions:**
  - Top GitOps & Audit Bar: `36px` height, `1px solid #27272a` bottom border.
  - Left Sidebar: `220px` fixed width, `1px solid #27272a` right border.
  - Table Rows: `32px` compact height with `1px solid #27272a` horizontal hairline separators.
  - Right Slide-Over Inspector: `420px` width, `1px solid #27272a` left border.
  - On-Demand Console Overlay: Floating `520px x 300px` window with `1px solid #3f3f46` border, no drop shadow.
- **Density Rule:** Maximize scannable operational data per viewport without scrolling clutter; keep padding tight (`8px`–`12px` inside panels, `4px`–`8px` gaps).
