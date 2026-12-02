# ark-planning

Architecture blueprints, product specifications, Oxide+Linear design system, Stitch wireframes, engineering standards, and TLA+ formal specifications for **Ark**.

## Contents

- [docs/BLUEPRINT.md](./docs/BLUEPRINT.md) — Ark Master Blueprint v2 (Zero-DB Bare GitOps, Sylva-style strict bootstrap DAG, 3-Stage Defense, Hybrid Go/Rust runtime, Single/Multi-Node Upgrade policy)
- [docs/ENGINEERING_STANDARDS.md](./docs/ENGINEERING_STANDARDS.md) — `pstack` `no-comments` rule, `everystate` TLA+ formal verification & trace conformance, `e2e` UI verification, Contract-First workflow
- [docs/PRD_AND_IA.md](./docs/PRD_AND_IA.md) — Product requirements, personas, 5-Zone Core Shell IA, core user flows, screen inventory
- [design/DESIGN.md](./design/DESIGN.md) — Ark Oxide + Linear dark-only design tokens, typography, and layout geometry
- [design/STITCH_MANIFEST.md](./design/STITCH_MANIFEST.md) — Stitch project, design system asset ID, generated screen IDs, and local wireframe artifacts
- [specs/tla/](./specs/tla/) — TLA+ formal state machine specs (`GitOpsWatchdog`, `NodeUpgrade`, `BootstrapDAG`) verified via `everystate`
