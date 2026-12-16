# Ark Engineering Standards

All repositories under `ark/` (`ark-proto`, `ark-control-plane`, `ark-web-console`, `ark-os-image`, `ark-migrator`, `ark-plugins`) enforce these four engineering rules.

---

## 1. Zero-Comments Rule (`pstack` / `no-comments` / Comment Sicko)

Adopted from `pstack` (`no-comments` skill): **Code must explain itself through crisp naming, types, and shallow control flow.**

### Forbidden
- Descriptive comments explaining *what* the next block of code does.
- Section-divider banners (`// === Helpers ===`), file headers, changelog blocks, or conversational AI-generated filler comments.
- Redundant doc comments that restate a function signature or field name.
- Commented-out dead code (use Git history instead).

### Sole Permitted Exception
A single concise line explaining a **non-inferable external constraint** that neither type checking nor static analysis can verify:
- Kernel, Talos, OVS, or Kubernetes API version quirks (`// Kube-OVN requires fixed IP annotation before pod creation`).
- External hardware/hypervisor protocol invariants (`// VDDK 8.0 requires explicit UnprepareForAccess even on read failure`).
- Explicit safety invariants (`// Must hold Lease lease-git-writer before mutating bare worktree`).

Before every commit or PR, run a comment audit (`no-comments` / Comment Sicko check) and delete all non-constraint comments.

---

## 2. Formal Verification with `everystate`

Reference: [`github.com/mattzcarey/everystate`](https://github.com/mattzcarey/everystate) (Rust TLA+ model checker).

### Required Workflow
1. **Model Before Implementing:** Any distributed state machine, concurrency protocol, lock, or upgrade/rollback lifecycle MUST have a `.tla` specification and `.cfg` model config in `ark-planning/specs/tla/` before writing production code.
2. **Model Check in CI:** Run `everystate` on every PR touching state machine specs or transition logic to verify all safety and liveness invariants hold exhaustively.
3. **Trace Conformance (`everystate conform`):** `ark-control-plane` emits structured state-transition event traces during integration runs. CI feeds those execution traces into `everystate conform` to prove the Go implementation never diverges from the verified TLA+ state machine.

### Core TLA+ Modules
- `specs/tla/GitOpsWatchdog.tla` — 3-Stage Defense, IP reservation lock, Create vs. Update Watchdog rollback, merge-conflict-free tree restore.
- `specs/tla/NodeUpgrade.tla` — Multi-node live migration vs. single-node user confirmation, sequential VM ACPI shutdown, pod quiesce, Talos A/B reboot & auto-rollback.
- `specs/tla/BootstrapDAG.tla` — Sylva-style strict stage ordering and selective reconciliation guarantees.
- `specs/tla/TLSMigration.tla` — Crash-safe Full (4-file) and Keyless (3-file) legacy TLS migration with target conflict preservation and post-verify cleanup.
- `specs/tla/UploadPackBudget.tla` — Bounded concurrent `git-upload-pack` slot semaphore and shared snapshot byte budget with LIFO release, cancellation, and I/O deadline recovery.
- `specs/tla/TLSBootstrapSync.tla` — Crash-safe self-bootstrap persistence order, unconditional PVC sync before publish, OutDir preflight conflict isolation, and external keyless CA preservation.
- `specs/tla/FluxWebhookRefresh.tla` — Monotonic `cacheGen` CAS receiver refresh, bounded 404 single retry, dual-path primary sub-timeout, `core/` commit skip, and webhook URL redaction.

---

## 3. End-to-End Verification with `e2e`

Reference: [`github.com/e2e-inc/e2e`](https://github.com/e2e-inc/e2e).

### Hybrid Testing Standard (`ark-web-console`)
Critical user journeys combine goal-driven natural language agent steps (`agent.act`, `agent.assert`) with deterministic Playwright-style assertions (`expect`) against exact monospace technical values (IPs, commit hashes, status pills):
1. Unified VM + Pod creation showing Stage 1/2/3 live transition and `Running` state.
2. Kube-OVN VPC/Subnet creation + topology wiring + security group rule verification.
3. Activity & Rollback Time-Machine inspection (semantic action log & rollback impact preview verification).
4. Single-Node Safe Upgrade confirmation gate and sequenced step visualization.
5. On-Demand floating Console overlay lifecycle (`>_ Console` open/close, no persistent dock).

### Pinned `e2e` Package Compatibility Matrix
- **Approved compatibility tuple (`ark-web-console`):** `e2e: "0.25.0"`, `@e2e-dev/core: "0.25.0"`, and `@e2e-dev/web: "0.17.0"` (exact versions with no `^`, pinned in `package.json`, locked via `bun.lock`, and installed with `bun install --frozen-lockfile`).
- `@e2e-dev/web` publishes on its own independent `0.17.x` version line whose `peerDependencies` require `e2e >=0.25.0 <1` and `@e2e-dev/core >=0.25.0 <1`.
- Release-gate tests must use deterministic locators/assertions (`--strict-cache`, zero `agent.assert`/`agent.waitFor`/`agent.extract` calls); package upgrades happen in their own dedicated PR.

---

## 4. Contract-First Multi-Repo Protocol (`ark-proto`)

1. No service endpoint, streaming payload, or plugin UI hook may be added ad-hoc inside `ark-control-plane` or `ark-web-console`.
2. Define Protobuf / ConnectRPC services and JSON Schemas in `ark-proto` first, run Buf breaking-change checks, and consume generated Go, TypeScript, and Rust bindings downstream.
3. All real-time UI state updates use ConnectRPC **Server Streaming** backed by Go `SharedInformer` events—never client interval polling.
