# Ark Master Blueprint v2

## 1. Product Vision & Core Philosophy

**Ark** delivers OpenStack-grade enterprise networking and multi-tenancy (VPC, subnets, security groups, RBAC) with Proxmox-level operational immediacy, while eliminating legacy distributed control plane sprawl (MariaDB, RabbitMQ, Gitea, manual YAML management).

### Core Pillars
1. **Immutable Appliance OS:** Custom Talos Linux (Vanilla Kubernetes, `cni: none`) with minimal `inlineManifests` bootstrapping into a strict dependency DAG.
2. **Zero-DB Invisible Bare GitOps:** Operators never touch Git or raw YAML. Every state mutation becomes a single atomic commit in an embedded bare Git repository (`state.git`) served directly by the Go Control Plane over HTTP Smart Protocol. Each commit is simultaneously the **immutable Audit Log** and **100% deterministic DR backup**.
3. **Core + Adapter + Plugin Harness:** The core strictly owns 4 primitives (`Workloads: VM+Pod`, `Networks: Kube-OVN`, `Storage: CSI Adapter`, `Nodes: Talos Role`). All extended capabilities (External DHCP/DNS, Kata MicroVM FaaS, DBaaS, AI MCP/Jev) mount dynamically as plugins via JSON Schema UI hooks.
4. **Max-Performance Hybrid Runtime:**
   - **Go Control Plane + Integrated Console Proxy:** Kubernetes `SharedInformer` in-memory index (`<1ms` reads), gRPC/ConnectRPC server streaming to the UI (zero polling), 3-Stage Defense, embedded bare `state.git`, Watchdog rollback, and a zero-allocation `sync.Pool` WebSocket proxy for VNC/Serial/Pod Exec sharing JWT + Kubernetes RBAC Impersonation without extra network hops.
   - **Rust Hot-Path Migrator (`ark-migrator`):** Dedicated strictly to high-throughput disk/block I/O and C FFI (`nbdkit-vddk` CBT, OpenStack Cinder/NBD, Proxmox QEMU NBD, `virt-v2v` VirtIO injection).

---

## 2. Multi-Repo Workspace Boundaries

Each repository has isolated write ownership and communicates exclusively through versioned contracts in `ark-proto`:

- `ark-planning/` — Architecture RFCs, PRD/IA, `DESIGN.md`, Stitch wireframes, TLA+ specs (`everystate`), engineering standards.
- `ark-proto/` — Central Buf/Protobuf & ConnectRPC service contracts (`WorkloadService`, `NetworkService`, `StorageService`, `NodeService`, `AuditService`, `PluginService`) + `plugin-manifest.schema.json`.
- `ark-control-plane/` — Go modular monolith: OIDC auth + K8s RBAC impersonation, `SharedInformer` cache, IP reservation mutex, Server-Side Dry-Run validator, embedded bare `state.git` HTTP Smart Server (`go-git` + K8s `Lease` writer lock), Watchdog, Manifest Adapters, Plugin Scanner, and `sync.Pool` VNC/Serial/Exec Console Proxy.
- `ark-web-console/` — React/TypeScript Oxide+Linear high-density UI, ConnectRPC streaming store, React Flow topology canvas, `PluginSlot` harness, and `e2e-inc/e2e` test suite.
- `ark-os-image/` — Talos Imager profiles, kernel args, system extensions, minimal `inlineManifests`, Sylva-style strict DAG bootstrap units, and `state-template/`.
- `ark-migrator/` — Rust warm migration engine (VMware/OpenStack/Proxmox).
- `ark-plugins/` — Official plugins (`ext-dns-dhcp`, `faas-kata`, `ai-jev-mcp`).

---

## 3. Zero-DB Embedded Bare Git Architecture

Gitea and external SQL databases are completely omitted:

1. **Internal Git HTTP Smart Server:** `ark-control-plane` exposes `/internal/git/state.git` directly over cluster-internal mTLS/token auth using `go-git` / `git-http-backend` semantics. Flux `GitRepository` pulls exclusively from this internal endpoint.
2. **Active-Passive Writer Serialization:** In multi-controller HA deployments, only the holder of the Kubernetes `Lease` (`ark-system/ark-git-writer`) executes Git commits, branch updates, and mirror pushes. Non-leader replicas serve `<1ms` Informer reads and forward write RPCs to the leader.
3. **External DR Mirroring:** After each atomic commit, an asynchronous background worker performs `git push --mirror` to configured off-cluster S3/Git backup targets without blocking the user write path.

---

## 4. 3-Stage Error Defense & Safe Watchdog Pipeline

Every mutating RPC (`Create`, `Update`, `Delete`) passes 3 enforced stages before/after entering `state.git`:

1. **Stage 1 — In-Memory Pre-flight (`<1ms`):**
   - Validates against `SharedInformer` cache: IP CIDR/conflict, VLAN collisions, node allocatable CPU/RAM/GPU, quota limits.
   - Acquires an in-memory **IP/Resource Reservation Mutex** for the target key.
   - Failure returns immediate `AlreadyExists` / `FailedPrecondition` (HTTP 409/400) with zero Git commit.
2. **Stage 2 — Kubernetes Server-Side Dry-Run (`~15ms`):**
   - Builds the full multi-resource manifest bundle (e.g., `Kube-OVN IP` + `CDI DataVolume` + `KubeVirt VirtualMachine`) and submits `ApplyOptions{DryRun: ["All"]}` under the caller's `Impersonate-User` / `Impersonate-Group` headers.
   - Admission webhook or RBAC rejections are parsed into structured field errors and returned immediately (HTTP 422/403) with zero Git commit; Stage 1 lock is released.
3. **Stage 3 — Atomic Single-Folder Commit & Safe Watchdog:**
   - Enforces the **1 Resource = 1 Isolated Directory** invariant (e.g., `tenants/<tenant>/vms/<vm-name>/`).
   - Writes all correlated manifests in a single atomic commit tagged with `[AUDIT] actor=... ip=... action=... op=create|update|delete target=...` and a structured `Ark-Action-Events` trailer/metadata payload (`CREATE_VM`, `ADD_NIC`, `CREATE_NETWORK`, `ATTACH_FLOATING_IP`, `ATTACH_VOLUME`, `RESIZE_VM`, `UPDATE_SG_RULE`, `AUTO_REVERT`, plus structured `before -> after` attribute deltas).
   - **Strict Invisible GitOps UI Rule:** The web console NEVER exposes raw Git diffs, branch names, or Kubernetes YAML file paths to operators; the Time-Machine renders exclusively structured semantic infrastructure actions and plain-language rollback impact previews.
   - Triggers Flux path-scoped reconciliation immediately and launches an asynchronous `Watchdog` monitor.
   - **Watchdog Safety Rules:**
     - **Create vs. Update Separation:** A failed `Create` rolls back cleanly so Flux `prune: true` removes orphaned ports/volumes/VMs. A failed `Update` **never deletes a running VM**—it restores only the target directory's previous Git tree snapshot.
     - **Merge-Conflict-Proof Revert:** If an intervening commit prevents a clean `git revert`, the Watchdog writes a forward **tree-restore commit** resetting `tenants/<tenant>/<kind>/<name>/` to the last known-good tree hash.
     - **Large Image Import Grace:** While `CDI DataVolume` reports `ImportInProgress` with advancing progress bytes/percentage, the 3-minute timeout is automatically extended via heartbeat leases.
     - **Fatal vs. Transient Error Triage:** Deterministic failures (`ProvisioningFailed`, unschedulable hardware, storage pool full) trigger automatic rollback. Transient pull/network failures (`ImagePullBackOff`, registry timeout) halt rollback and transition the workload to `Degraded / Needs Attention` so operators can inspect or retry without losing state.

---

## 5. Sylva-Style Strict Dependency Bootstrap & Selective Reconciliation

### 5.1. Ordered Bootstrap DAG (Zero Chicken-and-Egg Deadlocks)
`inlineManifests` inside Talos `MachineConfig` stay strictly minimal (CRDs + CNI + Flux core). Every infrastructure layer is gated by explicit `dependsOn` + Kubernetes `HealthCheck` readiness probes:

- **Stage 0 (`Talos OS + Kube-OVN CNI`):** Base node readiness, OVS kernel modules, pod & overlay networking online.
- **Stage 1 (`CSI Storage + Embedded Bare Git`):** Longhorn/Rook-Ceph CSI drivers healthy + bare `state.git` initialized and reachable.
- **Stage 2 (`KubeVirt + CDI + Core Adapters`):** Virtualization CRDs, `virt-handler`, and Kube-OVN/CSI adapter controllers ready.
- **Stage 3 (`Ark Control Plane + Web Console + Plugins`):** API server, Informer cache warm, ConnectRPC stream active, enabled plugins mounted.

### 5.2. Selective Reconciliation (No Blind Periodic Reconcile)
- **Static Infrastructure (`core/`, `adapters/`):** Reconciles **only** when the `SystemRelease` version manifest changes. Periodic cluster-wide resync storms are disabled.
- **Tenant Workloads (`tenants/<tenant>/`):** Reconciles immediately via targeted Flux webhook notifications scoped to the modified commit/path.

---

## 6. Zero-Bricking Multi-Node & Single-Node Upgrade Policy

### 6.1. Multi-Node Cluster (`nodes >= 2` with RWX Storage)
- Marks target node unschedulable and triggers `EvictionStrategy: LiveMigrate`, moving running VMs across nodes while preserving Kube-OVN MAC/IP addresses.
- Executes Talos A/B partition image swap and reboot. Bootloader auto-reverts to the prior slot if post-boot healthchecks fail.

### 6.2. Single-Node Appliance (`nodes == 1`, Proxmox-Style Safety Sequence)
Live migration is impossible on a single physical host; Ark enforces an interactive 5-step safety sequence:
1. **Explicit User Confirmation Gate:** UI/API blocks upgrade until the operator explicitly confirms all running VMs may be gracefully shut down.
2. **Sequential VM Graceful Shutdown:** Sends ACPI shutdown signals ordered by dependency/priority and waits for clean guest halt.
3. **Pod Cordon & Quiesce:** Cordons the node and pauses non-essential pods cleanly while flushing CSI storage.
4. **Talos A/B Image Swap & Reboot:** Swaps to the new immutable OS slot; automatic bootloader rollback triggers on healthcheck timeout.
5. **Reverse Auto-Restore:** Once K8s, Kube-OVN, and CSI pass Stage 0–2 gates, pods unpause and previously running VMs boot automatically in reverse order.

---

## 7. Node Roles & IAM Security

### Node Roles (Single-Node to Hundreds of Nodes)
Controlled solely via Kubernetes Node Labels & Taints:
- `node-role.cloudos.io/controller`: API Server, etcd, embedded `state.git`, FluxCD, Kube-OVN/KubeVirt controllers
- `node-role.cloudos.io/network-gw`: External physical switch uplinks, VPC NAT Gateways, BGP, DHCP/DNS
- `node-role.cloudos.io/compute`: KVM (`virt-handler`) and container workloads
- `node-role.cloudos.io/storage`: Longhorn / Rook-Ceph OSD storage pools

### IAM & RBAC Delegation
- **Authentication:** Embedded lightweight OIDC provider (Local Admin + WebAuthn/Passkey + external Keycloak/LDAP federation) issuing short-lived JWTs.
- **Authorization:** Zero custom RBAC database. `ark-control-plane` maps verified JWT claims directly to Kubernetes `Impersonate-User` and `Impersonate-Group` headers on every API call and dry-run, delegating 100% of authorization to Kubernetes Native RBAC.

---

## 8. Legacy Warm Migration (`ark-migrator`)

- **VMware vSphere:** vCenter API inventory extraction -> `nbdkit-vddk` CBT base copy to KubeVirt RWX PVC -> cutover delta sync -> `virt-v2v` VirtIO driver injection -> boot with identical MAC/IP.
- **OpenStack:** Neutron VPC/Subnet/SecurityGroup 1:1 translation into Kube-OVN CRDs + Cinder/Glance NBD streaming (zero-copy RBD metadata attach when sharing Ceph).
- **Proxmox VE:** `/api2/json` inventory scan + QEMU NBD drive mirroring.

---

## 9. UI/UX Phased Evolution Architecture (Classic Core First -> Next-Gen TODOs)

> **CRITICAL DIRECTIVE FOR AGENTS:**
> Phase 1–2 implements **strictly the Classic Core UI** (high-density tables, right slide-over creation drawers, immediate commits, action-centric audit log table, fuzzy `Cmd+K` jump).
> However, Phase 1 MUST enforce the **Forward-Compatible Contracts** below so Phase 5 Next-Gen UX features activate without rewriting the backend or frontend state layer.

### 9.1. Phase 1–2: Classic Core UI (Immediate Implementation Scope)
1. **Classic High-Density Data Tables (Default Fixed Views):**
   - `Workloads Table`: `[Type(VM/Pod)] | [Name] | [Subnet] | [Static IP (Mono)] | [Node] | [Specs (CPU/RAM/Disk)] | [Status Badge] | [Actions (Console / Migrate / Delete)]`
   - `Networks Table`: `VPC List` -> nested `Subnet Table (CIDR, VLAN ID, Gateway, Allocated IP Count / Total Pool)`
   - `Storage Table`: Top `Active CSI Adapter Switcher (Longhorn / Rook-Ceph)` + bottom `PVC Volume & Snapshot Table`
   - `Nodes Table`: `Talos Node List` + role toggle checkboxes (`[x] Controller`, `[x] Compute`, `[x] Storage`, `[x] Network-GW`)
2. **Classic Step-by-Step Creation Drawer (Right Slide-Over Form):**
   - `[+ New Workload]` / `[+ New Subnet]` opens a standard right slide-over form.
   - `onBlur` on static IP/spec inputs calls `TransactionService.ValidateTransaction` (`mode: IMMEDIATE`) and displays inline `Dry-Run Passed` (`#38bdf8` Sky Blue) or `IP Conflict` (`#f43f5e` Rose) beneath the form.
   - `[Commit & Deploy]` calls `TransactionService.CommitTransaction` immediately (no staging cart in Phase 1) and renders `Provisioning` (`#fbbf24` Amber) in the table row.
3. **Classic Action-Centric Audit Log Table & One-Click Revert:**
   - Top bar `[Audit History]` opens the classic activity table (`[Revision (7-char)] | [Timestamp] | [Actor & IP] | [Action Summary] | [Status] | [Details / Impact] | [Rollback]`), preserving **Invisible GitOps** (semantic actions only; zero raw Git diffs or YAML paths).
4. **Classic `Cmd+K` Quick Jumper:**
   - Pure fuzzy substring matching (no AI NL parsing) for menu jumps (`Go to Networks`) and resource row focus by IP/VM name.

### 9.2. Forward-Compatible Contracts (Enforced from Phase 1)
1. **Unified Batch `TransactionService` (`ark-proto/proto/ark/v1/transaction.proto`):**
   - Single-item classic forms always submit `operations: [...]` arrays to `ValidateTransaction` / `CommitTransaction` with `mode: TRANSACTION_MODE_IMMEDIATE` (Phase 5 unlocks `TRANSACTION_MODE_STAGED`).
2. **Frontend `TransactionStore` (Zustand):**
   - Defines `draftQueue: TransactionOperation[]` from Day 1. Phase 1 form submissions call `commitTransaction([singleOp])` directly; Phase 5 connects `addToDraft(op)`.
3. **Topology-Ready `ResourceRelations` (`common.proto`):**
   - `Workload`, `Subnet`, and `Volume` responses include `relations: { vpc_id, subnet_id, node_id, volume_ids }`, rendered as table columns in Phase 1 and reused directly as 2D graph edges in Phase 5.

### 9.3. [TODO / Post-MVP Backlog] Phase 5: Next-Gen Spatial & AI UX
- **[ ] TODO-UX 1: Transactional Draft Cart ("Terraform Plan in UI")** — Toggleable staging cart (`draftQueue` + `TRANSACTION_MODE_STAGED`) validating bundled VPC + Subnet + multi-VM changes in one Dry-Run and committing atomically.
- **[ ] TODO-UX 2: Spatial Patch-Bay Canvas (`@xyflow/react`) & Live `ovn-trace` Packet Debugger** — 2D patch-bay wiring (`eth0` drag-to-subnet binding DHCP/DNS) and interactive `ovn-trace` hop highlighting between two selected VMs.
- **[ ] TODO-UX 3: Visual Time-Machine Scrubbing Slider & Cherry-Pick Restore** — Timeline scrubber calling `ActivityService.GetRevisionSnapshot` to compare past vs. current resource graphs and cherry-pick single-resource restoration.
- **[ ] TODO-UX 4: `Jev` Ghost Blueprint Compiler (AI Intent Staging)** — `Cmd+K` natural language prompts compiled by `Jev` into `TransactionOperation[]` Ghost State previews with Dry-Run badges confirmed on Enter.
