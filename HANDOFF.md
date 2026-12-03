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

## 5. Implementation Status & Remaining Backlog
1. **Verified TLA+ Specs (`everystate 0.4.6` — Passed):**
   - `GitOpsWatchdog.tla`: 7,676 states generated, 3,019 distinct states, depth 23, 0 errors (`NoDoubleIPAllocation`, `EachResourceAtMostOneIP`, `RunningVMRetainsIPLock`, `NoZombieAfterCreateFail`, `UpdateNeverDeletesRunningVM`, `LockReleasedOnTerminalState`).
   - `NodeUpgrade.tla` (`SingleNode=TRUE`): 15 states generated, 13 distinct states, depth 12, 0 errors.
   - `NodeUpgradeMulti.cfg` (`SingleNode=FALSE`): 9 states generated, 7 distinct states, depth 6, 0 errors.
   - `BootstrapDAG.tla`: 71 states generated, 32 distinct states, depth 12, 0 errors.
2. **Completed Pre-Cluster Repositories (7 of 7 Complete & Verified):**
   - `ark-planning/`: Master Blueprint v2, PRD/IA, Zero-Green `DESIGN.md`, Stitch wireframes, TLA+ formal specs, standards.
   - `ark-proto/`: Buf/Protobuf + ConnectRPC contracts (`Workload`, `Network`, `Storage`, `Node`, `Activity`, `Plugin`, `Transaction`) & `plugin-manifest.schema.json`.
   - `ark-control-plane/`: Go Control Plane (`--mode=standalone|kubernetes` with `pkg/k8s/` `client-go` Dry-Run, K8s `Lease`, `ClusterSyncer`, KubeVirt VNC/Serial/Exec `SubresourceDialer`, `FluxNotifier` + `GitMirrorRunner`, `pkg/plugins/` scanner, `Dockerfile`, `deploy/k8s/`, `everystate conform` trace tests).
   - `ark-web-console/`: Classic Core UI (Zero-Green Electric Violet, high-density tables, `onBlur` dry-run drawer, action-centric Time-Machine, `Cmd+K`, Nginx reverse proxy `Dockerfile`, `deploy/k8s/`, Playwright E2E + live Go integration verified).
   - `ark-os-image/`: Talos v1.9.5 Imager profiles, MachineConfigs (`cni: none`, `<100KB` inline), Sylva Stage 0–3 DAG, `state-template/`, and Go + `everystate conform` verification (`BootstrapDAG.tla`).
   - `ark-migrator/`: Rust Cargo workspace (chunked CBT/sparse NBD streamer, VMware/OpenStack/Proxmox providers, `virt-v2v` identity preserver, CLI/Axum API, `Dockerfile`, `deploy/k8s/`).
   - `ark-plugins/`: Official plugins (`ext-dns-dhcp`, `faas-kata`, `ai-jev-mcp`), Go binaries, Helm charts, JSON Schema validator + cross-repo load verified against `ark-control-plane`.
   - **Deployment Runbook:** See [../README.md](../README.md) for full container build, Talos ISO build, `talosctl bootstrap`, and Stage 0–3 cluster bring-up commands.
3. **Remaining Post-Cluster / Phase 5 Backlog (`[TODO / Post-MVP]`):**
   - Bare-metal / KVM lab Talos ISO boot & cluster bring-up (`ark-os-image` + `kubectl` verification).
   - `TODO-UX 1`: Transactional Draft Cart (`TRANSACTION_MODE_STAGED`).
   - `TODO-UX 2`: Spatial Patch-Bay Canvas (`@xyflow/react`) & live `ovn-trace` debugger (using Phase 1 `relations` + Stitch `02` reference).
   - `TODO-UX 3`: Visual Time-Machine Scrubbing Slider (`GetRevisionSnapshot`) & cherry-pick restore.
   - `TODO-UX 4`: `Jev` Ghost Blueprint Compiler (`Cmd+K` AI intent staging backed by `ai-jev-mcp`).
