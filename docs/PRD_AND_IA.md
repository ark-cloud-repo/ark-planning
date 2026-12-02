# Ark — Product Requirements & Information Architecture (PRD & IA)

## 1. Target Personas & Experience Bar

1. **Single-Node Appliance Operator (Homelab / Edge):**
   - Expects Proxmox-level zero-friction installation from a single ISO, immediate web console access, no manual YAML/CLI debugging, and foolproof OS upgrades that explicitly ask before shutting down VMs.
2. **Enterprise Platform Admin:**
   - Expects OpenStack-level network isolation (multi-tenant VPCs, VLANs, BGP, NAT gateways, security groups), strict RBAC delegation, verifiable Git audit trail with instant Time-Machine rollback, and zero-downtime live migration across compute nodes.

### Performance & UX Targets
- **Read Latency:** `< 1ms` API response from Go `SharedInformer` memory cache; real-time ConnectRPC stream updates to UI.
- **Pre-flight Validation:** `< 1ms` instant conflict feedback before leaving the API server; `< 20ms` full K8s Server-Side Dry-Run validation.
- **Zero Git/K8s Exposure:** Users interact strictly with Infrastructure Primitives (`VMs`, `Pods`, `VPCs`, `Subnets`, `Volumes`, `Nodes`, `Snapshots/Revisions`). Git commits and Kubernetes CRDs are completely invisible behind the UI.

---

## 2. 5-Zone Core Shell Information Architecture

Every primary view shares an invariant 5-Zone Oxide+Linear desktop shell:

1. **Zone 1 — Top GitOps & Audit Bar (`36px` height):**
   - **Left:** Ark mark + Cluster/Tenant switcher (`prod-core`, `staging-edge`, `default`).
   - **Center:** `Cmd+K` Quick Navigator (jump-only navigation to any VM, Pod, IP, CIDR, VLAN, Node, or settings section in `<100ms`; never executes destructive actions directly from the command bar).
   - **Right:** Live GitOps sync pill (`● Synced rev: 7c4e1a` / `● Reconciling` / `● Reverting`) + **`[⏪ Audit & Rollback]`** button opening the Time-Machine modal.
2. **Zone 2 — Left Sidebar (`220px` fixed width):**
   - **`[CORE]` (4 immutable items):**
     1. `Workloads` (Unified VM + Pod management)
     2. `Networks` (Kube-OVN VPC, Subnets, VLANs, Security Groups)
     3. `Storage` (CSI Pools, RWX Volumes, Snapshots)
     4. `Nodes` (Talos OS, Node Roles, A/B Partitions, Upgrades)
   - **`[EXTENSIONS]` (Dynamic Harness Slots):**
     - Mounted automatically from enabled `PluginManifest` `uiHooks.sidebarMenu` entries (e.g., `External DNS/DHCP`, `Kata FaaS`, `Warm Migration`).
3. **Zone 3 — Center Main Stage:**
   - Dense tabular views (`32px` row height) and interactive `React Flow` topology canvases with zero decorative chrome.
4. **Zone 4 — Right Slide-Over Inspector (`420px` width):**
   - Contextual detail drawer triggered by selecting any row or topology node. Hosts monospace identifiers (IP, MAC, UUID, Commit SHA), resource controls, `[🔄 Live Migrate]`, `[>_ Open Console]`, and plugin-contributed inspector tabs.
5. **Zone 5 — On-Demand Floating Console Overlay:**
   - No permanent bottom terminal drawer wasting vertical space. Triggered **exclusively** when the operator clicks `[>_]` on a VM or Pod, opening a floating/dockable `noVNC`, `Serial`, or `xterm.js` window wired directly to the Go Console Proxy.

---

## 3. Core User Flows

### Flow A: Unified Workload Creation (`Workloads`)
1. Operator clicks `[+ Create Workload]` and chooses `Virtual Machine (KVM)` or `Container (Pod)`, target Subnet, static or auto IP, vCPU/RAM, and image/PVC.
2. Submit triggers the 3-Stage Defense pipeline:
   - UI shows real-time progress pill: `Pre-flight (<1ms)` -> `Dry-Run (14ms)` -> `Committed rev: 8f12c0` -> `Reconciling`.
   - If Stage 1 or 2 fails (e.g., IP `10.20.1.10` already reserved), form stays open with exact inline field error—nothing is written to `state.git`.
   - If Watchdog detects fatal provisioning failure, commit auto-reverts and UI surfaces the Rose `Auto-Reverted` audit event with exact reason.

### Flow B: Visual Network Wiring (`Networks`)
1. Operator views `React Flow` topology showing `External Physical Switch` -> `VPC` -> `Subnets (VLAN/CIDR)` -> attached `VMs & Pods`.
2. Clicking a Subnet opens the Right Inspector showing IP allocation density (`14 / 254 IPs`), Gateway, VLAN tag, Security Group rules, and any active plugin tab (e.g., `DNS/DHCP Sync` from `ext-dns-dhcp`).

### Flow C: Audit & Rollback Time-Machine (`Top Bar -> Audit & Rollback`)
1. Operator opens the Time-Machine Modal from the Top Bar.
2. Left pane lists atomic bare-Git commits with actor, timestamp, action badge (`CREATE`, `UPDATE`, `AUTO-REVERT`), and target path.
3. Right pane displays the unified YAML diff, 3-stage verification timings, and Watchdog status.
4. Clicking `[Dry-Run Revert]` validates revert safety via Stage 2; `[⏪ Revert]` executes atomic rollback (or conflict-safe forward tree-restore commit).

### Flow D: Safe Node Upgrade (`Nodes`)
1. **Multi-Node:** Clicking `[Upgrade Node]` automatically shows Live Migration drain plan (`EvictionStrategy: LiveMigrate`) and proceeds with zero downtime.
2. **Single-Node:** System detects `nodes == 1` and locks the `[Confirm & Start Upgrade]` button behind a mandatory explicit confirmation modal listing all running VMs, the 5-stage ordered sequence (`Confirm VM Shutdown -> Graceful ACPI Shutdown -> Pod Cordon/Quiesce -> Talos A/B Reboot -> Reverse Auto-Restore`), and a mandatory confirmation checkbox.

---

## 4. Phase 0 Screen & Wireframe Inventory

| Wireframe ID | View / Modal | Key Demonstrated Capabilities |
| :--- | :--- | :--- |
| `01-workloads-inspector` | Workloads (Table + Inspector + On-Demand Console) | Unified KVM+Pod rows, monospace technical columns, 5-Zone shell, Right Inspector, floating console overlay |
| `02-networks-topology` | Networks (Kube-OVN Topology + Inspector) | React Flow VPC/Subnet/VM/Pod wiring, CIDR utilization, Security Group rules, Extension Inspector tab |
| `03-timemachine-rollback` | Audit & Rollback Time-Machine Modal | Atomic commit log, `AUTO-REVERT` badge, monospace YAML diff, 3-stage timings, `[Dry-Run Revert]` / `[Revert]` |
| `04-nodes-upgrade` | Nodes & Single-Node Safe Upgrade Modal | Talos A/B slot status, node role tags, Single-Node warning, 5-step shutdown/quiesce/reboot gate + checkbox |
