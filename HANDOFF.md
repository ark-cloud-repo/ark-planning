# Ark — Cloud Session Handoff Guide

Read this file first when resuming **Ark** inside an Antigravity Remote Agent cloud session (or a new local session).

## 1. Project Identity & Multi-Repo Structure
- **Project Name:** `Ark` (Next-generation Private Cloud OS: OpenStack enterprise multi-tenancy/networking + Proxmox simplicity).
- **Repository Layout (Multi-Repo under `ark/`):**
  - `ark-planning/` — Architecture specs, PRD/IA, `DESIGN.md`, Stitch wireframes, TLA+ formal specs (`everystate`).
  - `ark-proto/` — Central Buf/Protobuf & ConnectRPC contract + Plugin Manifest JSON Schema (next to initialize).
  - `ark-control-plane/` — Go modular monolith: OIDC + K8s RBAC Impersonation, `SharedInformer` `<1ms` cache, IP reservation mutex, Server-Side Dry-Run, embedded bare `state.git` HTTP Smart Server (`go-git` + K8s `Lease` writer lock), Watchdog, Manifest Adapters, Plugin Scanner, integrated `sync.Pool` Console Proxy (VNC/Serial/Exec).
  - `ark-web-console/` — React/TS Oxide+Linear high-density UI, ConnectRPC streaming store, React Flow topology, `PluginSlot` harness, `e2e-inc/e2e` tests.
  - `ark-os-image/` — Custom Talos Linux Imager profiles, Sylva-style strict DAG bootstrap units, `state-template/`.
  - `ark-migrator/` — Rust block migration streamer (VMware VDDK/CBT, OpenStack Cinder/Neutron, Proxmox NBD).
  - `ark-plugins/` — Official plugins (`ext-dns-dhcp`, `faas-kata`, `ai-jev-mcp`).

## 2. Locked-In Architecture Decisions (v2)
1. **Zero-DB Invisible Bare GitOps:** No Gitea, MariaDB, or RabbitMQ. Go Control Plane embeds bare `state.git` over `/internal/git/state.git`; HA writes serialized by K8s `Lease`; async `git push --mirror` for DR backup.
2. **Action-Centric Time-Machine (Zero Git/YAML in UI):** Every commit carries structured `Ark-Action-Events` metadata (`CREATE_VM`, `ADD_NIC`, `CREATE_NETWORK`, `ATTACH_FLOATING_IP`, `ATTACH_VOLUME`, `RESIZE_VM`, `AUTO_REVERT`). The UI **never** displays raw Git diffs, branches, or YAML paths—only semantic action timelines, structured delta cards, and plain-language Rollback Impact Previews.
3. **Sylva-Style Strict Bootstrap DAG & Selective Reconciliation:** Minimal `inlineManifests` -> `Stage 0 (Talos + Kube-OVN)` -> `Stage 1 (CSI + Bare Git)` -> `Stage 2 (KubeVirt + Adapters)` -> `Stage 3 (Control Plane + Plugins)`. Static infra reconciles only on `SystemRelease` bump; tenant paths trigger on-demand via path-scoped webhooks.
4. **3-Stage Defense & Safe Watchdog:** Pre-flight (`<1ms`) -> K8s Server-Side Dry-Run (`~15ms`) -> Atomic single-folder commit (`1 resource = 1 isolated directory`). Create failure prunes; Update failure restores prior tree snapshot (never deletes running VM); conflict-safe forward tree-restore commit; `DataVolume ImportInProgress` heartbeat grace; transient errors pause in `Degraded / Needs Attention`.
5. **Max-Performance Language Split:** Go handles Control Plane + Console Proxy (sharing JWT & K8s RBAC Impersonation without extra hops); Rust handles strictly `ark-migrator` block I/O & FFI. ConnectRPC Server Streaming pushes UI state (zero polling).
6. **Single-Node Safe Upgrade Gate:** Multi-node uses `EvictionStrategy: LiveMigrate`. Single-node detects `nodes == 1` and enforces explicit user confirmation -> sequential VM ACPI shutdown -> Pod cordon/quiesce -> Talos A/B reboot (auto-rollback on health fail) -> reverse auto-restore.

## 3. Mandatory Engineering Standards
- **`pstack` `no-comments` Rule:** Zero narrative/explanatory/banner comments. Code explains itself; only 1-line non-inferable external protocol/OS constraint comments are permitted. See [docs/ENGINEERING_STANDARDS.md](./docs/ENGINEERING_STANDARDS.md).
- **Formal Verification (`everystate`):** All core state machines live in [specs/tla/](./specs/tla/) (`GitOpsWatchdog.tla`, `NodeUpgrade.tla`, `BootstrapDAG.tla`). Verify with `everystate` and validate Go runtime traces in CI with `everystate conform`.
- **UI E2E (`e2e`):** Verify `ark-web-console` using `github.com/e2e-inc/e2e` hybrid agent + deterministic assertions.

## 4. Clean Stitch Design System & Wireframes (Zero-Green Electric Violet)
- **Active Stitch Project:** `projects/7339713238430640501` (`Ark — Cloud OS Console`)
- **Design System Asset:** `assets/8113409105749475353` (`Ark Oxide Dark — Electric Violet`, `#8B5CF6` primary, `#38BDF8` sky-blue healthy/synced, `#E879F9` fuchsia migrating, `#FBBF24` amber warning, `#F43F5E` rose danger/rollback — **zero green**).
- **Screens & Local HTML/PNGs:** See [design/STITCH_MANIFEST.md](./design/STITCH_MANIFEST.md) and [design/stitch/](./design/stitch/).

## 5. Immediate Next Backlog
1. **Fix & Verify TLA+ Specs (`everystate`):**
   - Note: In `specs/tla/GitOpsWatchdog.tla`, ensure `ProvisionSucceeds` (or a completion reset step) resets `requests[r]` from `"Done"` back to `"Idle"` so `StartUpdate(r)` is reachable during model checking.
   - Install/build `github.com/mattzcarey/everystate` and run model checks on all 3 `.tla` + `.cfg` pairs.
2. **Initialize `ark-proto`:**
   - Create `buf.yaml`, `buf.gen.yaml`, Protobuf/ConnectRPC definitions (`WorkloadService`, `NetworkService`, `StorageService`, `NodeService`, `ActivityService` with `Ark-Action-Events`, `PluginService`), and `plugin-manifest.schema.json`.
3. **Phase 1 (`ark-web-console`):**
   - Scaffold React/TS + Tailwind + React Flow + ConnectRPC client using the downloaded Stitch HTML/CSS baselines in `design/stitch/*.html` and strict tokens from `design/DESIGN.md`.
