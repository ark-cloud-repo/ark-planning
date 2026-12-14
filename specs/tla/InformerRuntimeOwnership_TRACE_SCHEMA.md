# InformerRuntimeOwnership Trace Schema & Go Integration Guide

This document defines the 1:1 NDJSON trace contract between `InformerRuntimeOwnership.tla` and `pkg/k8s.ClusterSyncer` (`pkg/trace.Recorder`) for `everystate conform` verification against **100% standard KubeVirt v1.4.0** objects.

## 1. Model & Trace Overview

```mermaid
flowchart LR
    CB["Informer Callbacks (VM / VMI / LauncherPod)"] --> RT["vmRuntimeState Update + Pending/Running Backfill"]
    RT --> SEQ["UID-Isolated FirstSeq(v) (vmiSeq[v], podSeq[v]; never cross-UID SlotName)"]
    SEQ --> EVAL["Immediate Supersession Check (OwnerUID -> Gen -> Time -> IP -> Seq -> HasConfirmedCurrentGenVMI)"]
    EVAL -->|"Live Replacement or HasConfirmedCurrentGenVMI"| DROP["Suppress DEGRADED"]
    EVAL -->|"Unverified Running Pod (podGen <= vmGen, !vmiObserved)"| DEFER["Store in pendingFailures"]
    EVAL -->|"Not Superseded & Not Deferrable (incl. Unknown Active UID)"| EMIT["Emit DEGRADED / Failed"]
    RT --> REEVAL["Re-evaluate pendingFailures on Every Callback (incl. Pending VMI)"]
    REEVAL -->|"Confirmed Owner (Pending/Running VMI + Live Pod) or VM Deleted"| CLEAR["Discard Pending Entry"]
    REEVAL -->|"Still Deferrable"| KEEP["Keep in pendingFailures"]
    REEVAL -->|"Disproved (Foreign/Unknown Owner, Pod Gone/Failed, Stale)"| FLUSH["Flush & Emit DEGRADED / Failed"]
```

### Bounded Constants (`InformerRuntimeOwnership.cfg`) & Fixed `SlotName` Mapping

| Constant / Operator | Configured Value | Meaning in Go `ClusterSyncer` |
|---|---|---|
| `OwnerUIDs` | `{"u1", "u2"}` | Canonicalized non-empty `VirtualMachine` `metadata.uid` values (`"none"` = unset on VM, `"unknown"` = missing `ownerReferences` on VMI/Pod) |
| `VMIs` | `{"v1", "v2", "v3"}` | Canonicalized distinct VMI instance identities (`vmiUID`, or fallback `vmiName` only when `vmiUID == ""`) |
| `SlotName(v)` | `"v1" \|-> "n1"`, `"v2" \|-> "n2"`, `"v3" \|-> "n1"` | Models VMI name reuse across distinct UIDs (`"v1"` and `"v3"` share reused VMI name `"n1"` while `"v2"` represents distinct VMI name `"n2"` control) |
| `IPs` | `{"ip1", "ip2"}` | Canonicalized workload IPv4 addresses (`"none"` = empty IP slice, e.g. unset on `"Pending"` VMI) |
| `MaxGen` | `3` | Bounded generation rank (`0` = missing generation label/annotation, `1` = older generation, `2` = current generation, `3` = `canonGen >= 3` active generation or stale higher generation `> vmGeneration`, e.g. `12 > 2`) |
| `TimeBuckets` | `1..2` | Normalized `creationTimestamp` rank (`0` = unseen, `1` = base/earlier timestamp, `2` = strictly `.After(baseTime)`) |
| `MaxSeq` | `4` | Bounded per-runtime callback sequence counter (`0..4`) covering 3-UID name-reuse and VMI/launcher interleavings |

### Verified Safety Invariants (`InformerRuntimeOwnership.cfg`)

1. `TypeOK`
2. `PendingFailuresWellFormed`
3. `NoFalseDegradedOnConfirmedOrCandidateReplacement`
4. `NoUnverifiedHighGenMasksCurrentVMFailure`
5. `NoSilentDropOfDisprovedDeferredFailure`
6. `NoColdHistoricalSuppressionAfterActiveLauncher`
7. `StaleVMCallbackNeverDowngradesGeneration`
8. `UIDOrderIsolatedFromSharedNameHistory`
9. `ColdHistoricalSuppressionIsolatedByUID`
10. `UnknownActiveUIDNeverSuppressesColdFailure`

---

## 2. NDJSON Observation Format

Each trace file is newline-delimited JSON (`pkg/trace.Observation`), one JSON object per line:

1. **Line 1 (Initial State Snapshot):** Contains only `"state"` (omit `"action"` and `"params"`), matching `Init` across all 3 VMI slots `{"v1", "v2", "v3"}`.
2. **Lines 2..N (Callback Steps):** Each line records `"action"`, `"params"` (omitted for 0-argument `VMDelete`), and `"state"` after `ClusterSyncer` finishes processing the callback (including any `pendingFailures` discard/flush and `BatchObserver` emission).

### Initial Observation Example

```json
{"state":{"vmPresent":false,"vmDeleted":false,"vmUID":"none","vmGen":0,"vmMaxGen":0,"vmDesiredIP":"none","vmiObserved":{"v1":false,"v2":false,"v3":false},"vmiPhase":{"v1":"Absent","v2":"Absent","v3":"Absent"},"vmiOwner":{"v1":"unknown","v2":"unknown","v3":"unknown"},"vmiGen":{"v1":0,"v2":0,"v3":0},"vmiIP":{"v1":"none","v2":"none","v3":"none"},"vmiTime":{"v1":0,"v2":0,"v3":0},"vmiSeq":{"v1":0,"v2":0,"v3":0},"everActiveVMI":{"v1":false,"v2":false,"v3":false},"podPhase":{"v1":"Absent","v2":"Absent","v3":"Absent"},"podOwner":{"v1":"unknown","v2":"unknown","v3":"unknown"},"podGen":{"v1":0,"v2":0,"v3":0},"podIP":{"v1":"none","v2":"none","v3":"none"},"podTime":{"v1":0,"v2":0,"v3":0},"podSeq":{"v1":0,"v2":0,"v3":0},"everActivePod":{"v1":false,"v2":false,"v3":false},"nextSeq":0,"pendingFailures":[],"emittedDegraded":false,"emittedFatalVM":false}}
```

---

## 3. Actions, Parameter Signatures & `"Pending"` / Split-Timestamp Semantics

> [!WARNING]
> Standard KubeVirt v1.4.0 `VirtualMachine.status` (`kubevirt.io/api/core/v1.VirtualMachineStatus`) does **not** expose `status.vmiUID`, `status.activeVmiUID`, `status.vmiName`, or `status.activeVmiName`. `VMUpsert` takes **4 arguments** `[inUID, inGen, inDesiredIP, fatalStatus]`, and `activeVMI` / `staleActiveVMIs` have been removed from both the TLA+ state and the NDJSON schema so 100% of modeled fields correspond to real KubeVirt v1.4.0 objects.

| TLA+ Action | Go `ClusterSyncer` Entry Point | JSON `params` Array | Parameter Types & Allowed Values |
|---|---|---|---|
| `VMUpsert` | `onVMUpsert` / `HandleVMUpsert` | `[inUID, inGen, inDesiredIP, fatalStatus]` | `inUID`: `"u1" \| "u2"`<br>`inGen`: `1..3`<br>`inDesiredIP`: `"ip1" \| "ip2"`<br>`fatalStatus`: `bool` (`isFatalVMStatusString(detail)`) |
| `VMDelete` | `onVMDelete` / `HandleVMDelete` | *(omit `params` field; pass `Params: nil`)* | Zero parameters (`json:"params,omitempty"` omits `"params"`) |
| `VMIUpsert` | `onVMIUpsert` / `HandleVMIUpsert` | `[v, inOwner, inGen, inIP, inTime, inPhase]` | `v`: `"v1" \| "v2" \| "v3"`<br>`inOwner`: `"u1" \| "u2" \| "unknown"`<br>`inGen`: `1..3`<br>`inIP`: `"ip1" \| "ip2" \| "none"`<br>`inTime`: `1..2`<br>`inPhase`: `"Pending" \| "Running" \| "Failed"` |
| `VMIDelete` | `onVMIDelete` / `HandleVMIDelete` | `[v]` | `v`: `"v1" \| "v2" \| "v3"` |
| `LauncherPodUpsert` | `onLauncherPodUpsert` / `HandlePodUpsert` | `[v, inOwner, inGen, inIP, inTime, inPhase]` | `v`: `"v1" \| "v2" \| "v3"` (parent VMI slot)<br>`inOwner`: `"unknown"` (or known `vmiOwner[v]`)<br>`inGen`: `0..3`<br>`inIP`: `"ip1" \| "ip2"`<br>`inTime`: `1..2`<br>`inPhase`: `"Running" \| "Failed"` |
| `LauncherPodDelete` | `onLauncherPodDelete` / `HandlePodDelete` | `[v]` | `v`: `"v1" \| "v2" \| "v3"` (parent VMI slot) |

### `"Pending"` vs `"Running"` VMI Phase & Parent-Before-Child `CanSplitTime`

1. **Allowed VMI Transitions & IP Values:**
   - `Absent -> Pending`, `Absent -> Running`, `Absent -> Failed`
   - `Pending -> Running`, `Pending -> Failed`, `Pending -> Deleted` (`VMIDelete`)
   - `Running -> Running` (`inPlaceGenBump`: KubeVirt v1.4.0 same-UID generation annotation update `inGen > vmiGen[v]` with `inGen <= vmGen` across `ActiveU1IP1SlotDomain(v)` for both `v \in {"v1", "v2"}` and both `vmiTime[v] \in {1, 2}`, confirmed owner `"u1"`, `inIP = vmiIP[v]`, `inTime = vmiTime[v]`, preserving `vmiSeq[v]`/`nextSeq` and leaving any non-zero creation-time `podGen[v] <= vmiGen[v]` untouched)
   - `Running -> Failed`, `Running -> Deleted` (`VMIDelete`)
   - When `inPhase == "Pending"`, `inIP` may be `"none"` (empty `status.interfaces`, even when `podSeq[v] > 0`) or a valid IP matching `podIP[v]` when `podSeq[v] > 0` (`inIP # "none" => inIP = podIP[v]`). When `inPhase == "Running"`, `inIP` must be in `{"ip1", "ip2"}`.
2. **Ownership Confirmation & Backfill on `"Pending"`:**
   - A `"Pending"` VMI sets `vmiObserved[v] = true`, `vmiPhase[v] = "Pending"`, `everActiveVMI[v] = true`, allocates `vmiSeq[v]` on first observation, and is included in `LivePhases == {"Pending", "Running"}` (`rt.vmis`).
   - If a live (`Running`) launcher pod already exists for `v` with `podOwner[v] == "unknown"` (or `podGen[v] == 0`), `VMIUpsert(..., "Pending")` backfills `podOwner[v] = effOwner` and `podGen[v] = effGen` **before** re-evaluating `pendingFailures`.
   - Consequently, when a replacement launcher pod arrives `Running` first (`owner = "unknown"`) and defers an old VMI failure, the parent VMI arriving `"Pending"` with `owner = vmUID` immediately confirms ownership on the live replacement runtime and clears `pendingFailures` without emitting `DEGRADED/Failed` (`informer_06`, `informer_08`, `informer_09`). Conversely, if `"Pending"` reveals `owner != vmUID` (or `owner == "unknown"`), `vmiObserved[v]` becomes `true`, `CandidatePodDefersFailureIn` ceases to hold, and `pendingFailures` flushes to `DEGRADED/Failed` (`informer_10`).
3. **Separate Parent VMI vs Child Launcher Pod `creationTimestamp` (`vmiTime[v] <= podTime[v]` Across Generations `1..3`):**
   - KubeVirt creates the parent `VirtualMachineInstance` at `t0` **before** its child `virt-launcher` Pod at `t1 >= t0`, regardless of whether the VMI callback arrives first (e.g. `v1` `Running` at `t0`, then `pod-1` `Running` at `t1 = t0 + 1s` in `informer_15`–`informer_18`, or replacement `v2` `Running` at `t0`, then `pod-2` `Running` at `t1` at `vmGen = 3` in `informer_27`–`informer_28`) or the Pod callback arrives first (e.g. `pod-1` `Running` at `t1 = t0 + 1s`, then `v1` `Pending -> Running` at `t0` at `vmGen = 3` in `informer_19`; `pod-2` `Running` at `t1`, then `v2` `Pending -> Running` at `t0` at `vmGen = 3` in `informer_29`; or `pod-2` `Running` at `t1`, then `v2` `Pending` at `t0` in `informer_08`–`informer_10`).
   - `CanSplitTime(v)` enables `vmiTime[v] = 1 < podTime[v] = 2` symmetrically for **both** `v \in {"v1", "v2"}` across `vmGen \in {1, 2, 3}` (`vmMaxGen = 3` with `ActiveU1IP1SlotDomain(v)`: `v = "v1"` before `v2` is used, and replacement `v = "v2"` with `vmiTime["v1"] <= 1` once `CleanRetiredV1` holds), while `VMIUpsert` also permits `"Pending" -> "Running"` on replacement `v2` at `vmGen = 3` across `ActiveU1IP1SlotDomain("v2")` for **both** `vmiTime["v1"] \in {1, 2}` (equal bucket-2 `vmiTime["v2"] = 2, podTime["v2"] = 2` as well as split `vmiTime["v2"] = 1 < podTime["v2"] = 2` when `vmiTime["v1"] <= 1`), and `TypeOK` enforces `\A v \in VMIs : (vmiObserved[v] /\ podSeq[v] > 0) => vmiTime[v] <= podTime[v]`.
   - Do **not** alter or equalize VMI/Pod timestamps in `pkg/k8s/informer_trace.go`: `canonTime` faithfully maps `t0 <= baseTime -> 1` and `t1.After(baseTime) -> 2`.
4. **KubeVirt v1.4.0 Same-UID `Running` VMI In-Place Generation Update (`inPlaceGenBump` & `podGen[v] <= vmiGen[v]` Across `v1`/`v2` & Time Buckets `{1, 2}`):**
   - In KubeVirt v1.4.0 (`pkg/virt-controller/watch/vm/vm.go#L1393-L1432`), when `VirtualMachine.metadata.generation` bumps (e.g. `1 -> 2`, `1 -> 3`, or `2 -> 3`) without a VMI template change, `virt-controller` updates the generation annotation (`vm.kubevirt.io/generation` / `kubevirt.io/vm-generation`) in-place on the **same already-`Running` VMI UID** (`vmiPhase[v] = "Running" -> "Running"`, `vmiGen[v] = 1 -> 2 -> 3`), while its existing `virt-launcher` Pod retains its creation-time generation annotation (`podGen[v] = 1`, matching `pkg/k8s/informer_vmi_handlers.go:74` which backfills `pod.vmGen` only when `pod.vmGen == 0`).
   - Both `VMIUpsert` and `LauncherPodUpsert` allow `podGen[v] <= vmiGen[v]` symmetrically across `v \in {"v1", "v2"}` (both first VMI `v1` and replacement VMI `v2` after `SlotRetired("v1")`) and across **both** timestamp buckets `vmiTime[v] \in {1, 2}` (equal-bucket `podTime[v] = vmiTime[v]` in `informer_20`, `informer_24`, `informer_26`, `informer_30`, `informer_32`–`informer_34` and split `vmiTime[v] = 1 < podTime[v] = 2` in `informer_21`–`informer_23`, `informer_25`, `informer_31`). When `podSeq["v1"] > 0`, `CleanRetiredV1` requires `vmiPhase["v1"] = "Deleted"`, `podPhase["v1"] = "Deleted"`, `{vmiSeq["v1"], podSeq["v1"]} = {1, 2}` (accepting both VMI-first and Pod-first initial observation orders on `v1`), `vmiTime["v1"] \in {1, 2}`, `vmiTime["v1"] <= podTime["v1"]`, and `podGen["v1"] <= vmiGen["v1"]` after `v1` and its creation-gen launcher pod are deleted in either order (`LauncherPodDelete -> VMIDelete` or `VMIDelete -> LauncherPodDelete`) before a gen-3 replacement `v2` starts (`informer_30`–`informer_34`: VMI-first bucket 1 in `informer_30`–`informer_31`, VMI-first bucket 2 in `informer_32`, Pod-first bucket 1 with Pod-first `v2` in `informer_33`, and Pod-first bucket 2 with VMI-first delete and `v2` `Failed` in `informer_34`), alongside single-slot/replacement in-place `Running -> Running` bumps (`informer_20`, `informer_23`–`informer_26`), subsequent launcher `Failed` and VMI `Failed` callbacks in either order (`informer_21`, `informer_22`, `informer_26`, `informer_31`, `informer_34`), and cold arrival of an existing lower-gen launcher pod after its parent VMI has bumped (`informer_22`).
5. **Preserved `"Pending"` vs `"Running"` Semantic Distinction:**
   - `summarizeVMRuntimeLocked` keeps aggregate status `WORKLOAD_STATUS_PROVISIONING` until at least one VMI is `"Running"`.
   - A `"Pending"` VMI does **not** satisfy `Running`-only IP-healthy checks (`entryHealthyDesired` in `VMIEntrySupersedesIn`, `UnobservedPodSupersededByRunningVMIIn`, or `StepFalseDegraded` VMI-only branch).

> [!IMPORTANT]
> `everystate conform` rejects `"params": []` on 0-parameter TLA+ operators. Always leave `Observation.Params = nil` when recording `VMDelete` so `encoding/json` omits `"params"`. For duplicate K8s informer callbacks that do not change any canonicalized state field or emit an observation, either skip recording the duplicate no-op in the trace adapter or pass `-stutter` to `everystate conform`.

---

## 4. State Fields & Types

All 25 runtime fields below map 1:1 to real KubeVirt v1.4.0 `vmRuntimeState` + `BatchObserver` outputs (`auditViolation` is an internal TLA+ invariant latch left omitted/unconstrained in JSON traces):

| JSON Field | JSON Type | Initial Value | Go `ClusterSyncer` Source |
|---|---|---|---|
| `vmPresent` | `bool` | `false` | `rt.vmPresent` |
| `vmDeleted` | `bool` | `false` | `rt.vmDeleted` |
| `vmUID` | `string` | `"none"` | Canonicalized `rt.vmUID` (`""` -> `"none"`) |
| `vmGen` | `int` | `0` | Canonicalized `rt.vmGeneration` (`0..3`) |
| `vmMaxGen` | `int` | `0` | Highest canonical `inGen` delivered to `onVMUpsert` for current `rt.vmUID` (resets on new `vmUID`) |
| `vmDesiredIP` | `string` | `"none"` | Canonicalized primary `rt.desiredIPs` (`nil`/`[]` -> `"none"`) |
| `vmiObserved` | `map[string]bool` | `{"v1":false,"v2":false,"v3":false}` | `_, ok := rt.vmiMetaByKey[v]` |
| `vmiPhase` | `map[string]string` | `{"v1":"Absent","v2":"Absent","v3":"Absent"}` | `"Absent"`, live `"Pending"` / `"Running"`, terminal `"Failed"`, or `"Deleted"` after `onVMIDelete` |
| `vmiOwner` | `map[string]string` | `{"v1":"unknown","v2":"unknown","v3":"unknown"}` | Canonicalized `rt.vmiMetaByKey[v].ownerVMUID` (`""` -> `"unknown"`) |
| `vmiGen` | `map[string]int` | `{"v1":0,"v2":0,"v3":0}` | Canonicalized `rt.vmiMetaByKey[v].vmGen` (`0..3`) |
| `vmiIP` | `map[string]string` | `{"v1":"none","v2":"none","v3":"none"}` | Canonicalized `rt.vmiMetaByKey[v].liveIPs` (`"none"` if empty) |
| `vmiTime` | `map[string]int` | `{"v1":0,"v2":0,"v3":0}` | Normalized `rt.vmiMetaByKey[v].creationTime` rank (`0` = unseen, `1` = base, `2` = later) |
| `vmiSeq` | `map[string]int` | `{"v1":0,"v2":0,"v3":0}` | `rt.vmiSeqByKey[v]` (`0..4`) |
| `everActiveVMI` | `map[string]bool` | `{"v1":false,"v2":false,"v3":false}` | UID-isolated `rt.everActiveVMI[v]` when `v` has a UID (fallback `rt.everActiveVMIName[name]` **only** when `vmiUID == ""`) |
| `podPhase` | `map[string]string` | `{"v1":"Absent","v2":"Absent","v3":"Absent"}` | `"Absent"`, live `"Running"`, terminal `"Failed"`, or `"Deleted"` after `onLauncherPodDelete` |
| `podOwner` | `map[string]string` | `{"v1":"unknown","v2":"unknown","v3":"unknown"}` | Canonicalized `pod.ownerVMUID` (preserved on last pod meta after terminal/delete; `""` -> `"unknown"`) |
| `podGen` | `map[string]int` | `{"v1":0,"v2":0,"v3":0}` | Canonicalized `pod.vmGen` (`0..3`) |
| `podIP` | `map[string]string` | `{"v1":"none","v2":"none","v3":"none"}` | Canonicalized `pod.liveIPs` (`"none"` if empty) |
| `podTime` | `map[string]int` | `{"v1":0,"v2":0,"v3":0}` | Normalized `pod.creationTime` rank (`0..2`) |
| `podSeq` | `map[string]int` | `{"v1":0,"v2":0,"v3":0}` | UID-isolated `pod.seq` / `rt.podSeqByVMIKey[v]` (`0..4`) |
| `everActivePod` | `map[string]bool` | `{"v1":false,"v2":false,"v3":false}` | `rt.everActivePod[podKey]` for slot's pod |
| `nextSeq` | `int` | `0` | `int(rt.nextRuntimeSeq)` (`0..4`) |
| `pendingFailures` | `[]string` | `[]` | Sorted canonical VMI slots currently held in `rt.pendingFailures` |
| `emittedDegraded` | `bool` | `false` | Cumulative latch: `true` once `ClusterSyncer` emits `WORKLOAD_STATUS_DEGRADED` with `StatusDetail: "Failed"` |
| `emittedFatalVM` | `bool` | `false` | Cumulative latch: `true` once `onVMUpsert` emits fatal VM status (`ErrImagePull`, `ImagePullBackOff`, `CrashLoopBackOff`, etc.) |

---

## 5. `SlotName` & `v1`/`v2`/`v3` Canonicalizer Rules for Go `pkg/k8s/informer_trace.go`

To record real Kubernetes / unit-test objects into bounded constants cleanly across 2-UID and 3-UID (name-reuse) traces:

1. **VM Owner UIDs (`"u1"`, `"u2"`):** Map non-empty VM UIDs in order of first appearance (`first -> "u1"`, `second -> "u2"`). Map `""` on `rt.vmUID` to `"none"`, and `""` on VMI/Pod `ownerVMUID` to `"unknown"`.
2. **VMI Slots (`"v1"`, `"v2"`, `"v3"`) & `SlotName` Alignment:**
   - Always initialize all three slots `slots := []string{"v1", "v2", "v3"}` in `newInformerTraceAdapter` and `buildStateLocked`.
   - Do **not** pass or canonicalize any VMI UID/name in `recordVMUpsertLocked` (`Params: []any{inUID, inGen, inDesiredIP, fatalStatus}`), and omit `activeVMI` and `staleActiveVMIs` from `buildStateLocked`.
   - Key both VMIs and `virt-launcher` pods primarily by non-empty `vmiUID` (`key := vmiUID`; fall back to `key = vmiName` **only** when `vmiUID == ""`). Never merge two distinct non-empty `vmiUID` values onto the same slot even when their `vmiName` is identical.
   - Assign canonical slots in `a.vmiMap` strictly in order of first appearance across `VMIUpsert`, `VMIDelete`, `LauncherPodUpsert`, and `LauncherPodDelete`:
     - **1st distinct VMI key:** assign `"v1"` (`SlotName("v1") = "n1"`).
     - **2nd distinct VMI key:** assign `"v2"` (`SlotName("v2") = "n2"` — distinct-name control / intermediate slot).
     - **3rd distinct VMI key:** assign `"v3"` (`SlotName("v3") = "n1"` — reused-name VMI slot sharing `"n1"` with `"v1"`).
   - **Supported 3-UID name-reuse modes:**
     1. *Runtime sequence ordering (`informer_07`):* Retired launcher `"v1"` (`"n1"`, `seq = 1`) -> competing candidate launcher `"v2"` (`"n2"`, `seq = 2`) -> current VMI `"v3"` (`"n1"`, `seq = 3`).
     2. *Observed current-gen VMI cold-historical suppression (`informer_11`, `informer_12` & symmetric first-seen Go traces):* Current-gen VMI (`owner = "u1"`, `gen = 2`, `everActiveVMI = true`, sharing name `"n1"` on `"v3"` in static traces `informer_11`–`informer_12` or `"v1"` in first-seen Go `canonVMI` traces) is observed live (and optionally deleted via `VMIDelete`), after which cold-historical (`gen = 1 < vmGen = 2`, `!everActive`) VMI or `virt-launcher` Pod `Failed` callbacks from both the reused name (`"n1"`) and distinct name (`"n2"`) are suppressed solely via `HasConfirmedCurrentGenVMI`.
3. **IPs (`"ip1"`, `"ip2"`, `"none"`):** Map primary IPv4 strings in order of first appearance (`first -> "ip1"`, `second -> "ip2"`). Map empty IP slice (`len(ips) == 0 || ips[0] == ""`, such as a `"Pending"` VMI before IP assignment) to `"none"`.
4. **Generations (`0..3`):**
   - `rawGen <= 0` -> `0`.
   - `1` -> `1`, `2` -> `2`, `rawGen >= 3` -> `3` (or preserve `<, ==, >` rank against `rt.vmGeneration`).
5. **Creation Timestamps (`1..2`):** Initialize `baseTime` to the earliest timestamp in the test (e.g. `t0`); map timestamps `<= baseTime` to `1` and timestamps strictly `.After(baseTime)` (e.g. `t1 = t0 + 1s`) to `2`. Unobserved slots keep `0`.

---

## 6. Critical Go `ClusterSyncer` Requirements (`r3`–`r12`)

### 6.1 UID-Isolated Runtime Ordering & Active History (`r5` Fix)
1. **`firstActiveRuntimeSeq` (`pkg/k8s/informer_state.go`):**
   When `vmiKey != ""` (a non-empty VMI UID is known), compute the earliest sequence **strictly** from UID-scoped maps (`rt.vmiSeqByKey[vmiKey]`, `rt.podSeqByVMIKey[vmiKey]`, and `rt.podSeqByKey[podKey]`). **Never** include `rt.podSeqByVMIName[vmiName]` when `vmiKey != ""`.
2. **UID-Isolated `everActiveVMI` (`pkg/k8s/informer_vmi_handlers.go`, `pkg/k8s/informer_launcher_handlers.go` & `pkg/k8s/informer_trace.go`):**
   When `vmiKey != ""` (`u.GetUID() != ""` / `pod.vmiUID != ""`), evaluate `wasEverActive` and trace `everActiveVMI[slot]` from `rt.everActiveVMI[vmiKey]` (and UID-matched active launcher pods), consulting `rt.everActiveVMIName[name]` **only** when `vmiKey == ""`.

### 6.2 Parent-Before-Child Separate Timestamps Across `vmGen \in {1, 2, 3}` & `v \in {"v1", "v2"}` (`r6`–`r10` Fix)
KubeVirt creates `VirtualMachineInstance` (`t0`) before its `virt-launcher` Pod (`t1 = t0 + 1s`) on **every** boot, including both the very first VMI `v1` (`informer_15`–`informer_19`) and replacement VMI `v2` after `v1` is retired (`informer_08`–`informer_10`, `informer_25`–`informer_29`) across generations `1`, `2`, and `>= 3` (`canonGen -> 3`), as well as bucket-2 timestamps (`t > baseTime -> 2`, e.g. `v1` at `t0`, `v2` at `t1`, `pod-2` at `t2`). Keep `pkg/k8s/informer_trace.go`'s `canonTime` unmodified (`<= baseTime -> 1`, `> baseTime -> 2`) and include Go `everystate conform` tests covering both `v1` and replacement `v2` across `vmGen \in {1, 2, 3}` (VMI-first, Pod-first, bucket-2, and subsequent `Failed`).

### 6.3 Real KubeVirt v1.4.0 Observed-Replacement Proof (`HasConfirmedCurrentGenVMI`) & Unknown-Active-UID Failure Emission (`r8` Block Fix)
Standard KubeVirt v1.4.0 `VirtualMachine.status` has **no** `vmiUID`, `activeVmiUID`, `vmiName`, or `activeVmiName` fields:
1. **Remove Non-Existent VM Status Active-VMI Extraction & State:**
   Remove `extractVMActiveVMI`, `rt.activeVMIUID`, `rt.activeVMIName`, `rt.staleActiveVMIUIDs`, `rt.staleActiveVMINames`, and `isActiveVMIIdentityTrustworthy` from `pkg/k8s/` so `ClusterSyncer` relies strictly on real KubeVirt v1.4.0 `VirtualMachine`, `VirtualMachineInstance`, and `virt-launcher` `Pod` fields.
2. **Replace Cold-Historical Suppression with `hasConfirmedCurrentGenVMI`:**
   In `onVMIUpsert` and `onLauncherPodUpsert`, suppress an older-generation cold-historical failure (`!wasEverActive`) **if and only if** `ClusterSyncer` has actually observed a distinct, ever-active VMI owned by the current VM at `vmGen >= rt.vmGeneration` (`HasConfirmedCurrentGenVMI`):
   - `rt.vmGeneration > 0 && failGen > 0 && failGen < rt.vmGeneration && !wasEverActive`
   - There exists a recorded VMI `meta` in `rt.vmiMetaByKey` (with key `k`) such that:
     - **Distinct VMI identity (by UID when both have UIDs):** if `failVMIUID != "" && meta.uid != ""`, require `meta.uid != failVMIUID` (never reject a witness merely because `meta.name == failVMIName`!); otherwise require `k != failKey && (failVMIName == "" || meta.name != failVMIName)`.
     - **Ever active (`eVMI[c]`):** `rt.everActiveVMI[k]` is `true` (or `meta.uid == "" && rt.everActiveVMIName[meta.name]`; a dead-on-arrival VMI only ever seen in terminal `Failed`/`Succeeded` phase never qualifies).
     - **Verified VM ownership (`u # "none" => vOwn[c] = u`):** when `rt.vmUID != ""`, require `meta.ownerVMUID == rt.vmUID` (foreign-owner VMIs and unverified `ownerVMUID == ""` VMIs **never** serve as witnesses; unobserved pods without an observed VMI in `rt.vmiMetaByKey` **never** serve as witnesses).
     - **Current generation (`vG[c] >= g /\ vG[c] > fGen`):** `meta.vmGen >= rt.vmGeneration && meta.vmGen > failGen`.
3. **Unknown Active UID Must Emit `DEGRADED/Failed` (`UnknownActiveUIDNeverSuppressesColdFailure`):**
   When a standard KubeVirt v1.4.0 VM is at `metadata.generation = 2` (e.g. template updated while `gen = 1` VMI is still the active instance, or informer starts at `vmGen = 2` before any `gen >= 2` VMI exists) and no `gen >= 2` owned VMI has been observed (`!hasConfirmedCurrentGenVMI`) and no live replacement supersedes or defers the failure, the first `Failed` callback from the `gen = 1` VMI (`informer_13`) or `gen = 1` `virt-launcher` Pod (`informer_14`) **must** emit `WORKLOAD_STATUS_DEGRADED` / `"Failed"`.

### 6.4 KubeVirt v1.4.0 Same-UID `Running` VMI Generation Update, Retired `CleanRetiredV1` Restart & Lock-Ordered Trace Recording (`r9`–`r12` Fix)
1. **Same-UID `Running` VMI Generation Bump Across `v1`/`v2`, Retired `CleanRetiredV1` (`{vmiSeq["v1"], podSeq["v1"]} = {1, 2}`, `vmiTime["v1"] \in {1, 2}`, `vmiTime["v1"] <= podTime["v1"]`, `podGen["v1"] <= vmiGen["v1"]`) & Gen-3 Restart (`informer_20`–`informer_26`, `informer_30`–`informer_34`):**
   Keep `onVMIUpsert` (`pkg/k8s/informer_vmi_handlers.go:74`) updating `rt.vmiMetaByKey[vmiKey].vmGen` and `rt.vmis[vmiKey].vmGen` in-place while backfilling `pod.vmGen` only when `pod.vmGen == 0`, and include Go `everystate conform` cases covering first VMI `v1` at bucket `1` and bucket `2` (`t0 > baseTime`) across both VMI-first (`vmiSeq=1, podSeq=2`) and Pod-first (`podSeq=1, vmiSeq=2`) callback orders, retired bumped `v1` (`podGen["v1"] = 1 <= vmiGen["v1"] = 2`, deleted with its launcher pod in either `LauncherPodDelete -> VMIDelete` or `VMIDelete -> LauncherPodDelete` order) followed by gen-3 replacement `v2` + launcher (VMI-first and Pod-first, `Running` and `Running -> Failed`) at bucket `2` (`informer_30`–`informer_34`), replacement VMI `v2` after `v1` deletion (both split `vmiTime=1, podTime=2` and bucket-2 `vmiTime=2, podTime=2`, with or without launcher observation), multi-step/coalesced bumps (`1 -> 2`, `1 -> 3`, `2 -> 3`), and subsequent `Failed` callbacks from the creation-gen launcher pod and bumped VMI.
2. **State-Commit-Ordered Trace Serialization:**
   Enqueue or write `trace.Observation` inside the same `s.mu` critical section (or via a FIFO queue appended while holding `s.mu`) so concurrent `onVMUpsert`, `onVMIUpsert`, and `onLauncherPodUpsert` callbacks never invert NDJSON file line order relative to `s.mu` state transitions.

---

## 7. Canonical Trace Suite & Verification Commands

*Note: When copied into `ark-planning/specs/tla/traces/`, `trace_NN_*.ndjson` maps 1:1 to `informer_NN_*.ndjson`.*

| Trace File | Scenario Verified |
|---|---|
| `traces/informer_01_same_gen_replacement_launcher_first.ndjson` | Same-gen replacement launcher arrives `Running` (`unknown` owner) before old VMI fails -> deferred -> replacement VMI `Running` confirms `u1` -> resolved without `DEGRADED` |
| `traces/informer_02_deferred_disproved.ndjson` | Same-gen candidate launcher defers old VMI failure -> candidate VMI reveals foreign owner `u2` -> flushed immediately to `DEGRADED/Failed` |
| `traces/informer_03_r3_recreate_unverified_high_gen.ndjson` | Stale higher-gen (`gen=3 > vmGen=2`) unverified launcher pod never defers or masks current recreated VM (`u2`) failure |
| `traces/informer_04_r3_launcher_before_vmi_cold_historical.ndjson` | Launcher pod active & deleted at `gen=1` before VM bumps to `gen=2` marks runtime `everActive` so `gen=1` VMI failure is not suppressed as cold-historical |
| `traces/informer_05_vm_callback_stale_and_fatal.ndjson` | Stale lower-gen 4-arg `VMUpsert` never downgrades `vmGen`/`vmDesiredIP`; fatal VM `printableStatus` sets `emittedFatalVM` |
| `traces/informer_06_pending_vmi_confirms_ownership.ndjson` | Equal-timestamp control (`vmiTime=1, podTime=1`): candidate launcher arrives `Running` first, `v1` failure deferred, parent VMI `v2` arrives `"Pending"` (`ip="none"`, `owner="u1"`) confirming ownership without `DEGRADED/Failed`, then `"Pending" -> "Running"` |
| `traces/informer_07_name_reuse_distinct_uid_no_false_deferral.ndjson` | `v1` (`SlotName="n1"`, `seq=1`) launcher arrives & deletes, unverified launcher `v2` (`SlotName="n2"`, `seq=2`, `t=1`) arrives `Running`, current VMI `v3` reusing `SlotName="n1"` (`seq=3`, `t=1`) arrives `Running` then `Failed` -> UID-isolated `FirstSeq("v3")=3 > podSeq("v2")=2` emits `DEGRADED/Failed` immediately (NOT deferred) |
| `traces/informer_08_pending_vmi_earlier_than_launcher_confirms_ownership.ndjson` | Parent VMI `v2` created at `t0` (bucket `1`) < child launcher Pod created at `t1=t0+1s` (bucket `2`) arriving `Running` FIRST -> `v1` fails and defers -> `v2` arrives `"Pending"` (`inTime=1 < podTime["v2"]=2`, `inIP="none"`, `owner="u1"`) confirming ownership and clearing `pendingFailures` without `DEGRADED/Failed` -> transitions `"Pending" -> "Running"` |
| `traces/informer_09_pending_vmi_with_ip_earlier_than_launcher_confirms.ndjson` | Distinct-timestamp parent-before-child (`vmiTime["v2"]=1 < podTime["v2"]=2`) where `v2` arrives `"Pending"` with assigned `inIP="ip1"` and `owner="u1"`, clearing `pendingFailures` without `DEGRADED/Failed`, then `"Pending" -> "Running"` |
| `traces/informer_10_pending_vmi_foreign_owner_earlier_than_launcher_flushes.ndjson` | Distinct-timestamp parent-before-child (`vmiTime["v2"]=1 < podTime["v2"]=2`) where `pod-2` arrives `Running` at `t1` (bucket `2`), `v1` fails and defers, and `v2` arrives `"Pending"` at `t0` (bucket `1`) with foreign owner `"u2"`, flushing `pendingFailures` immediately to `DEGRADED/Failed` |
| `traces/informer_11_confirmed_vmi_reused_name_cold_historical_vmi_suppressed.ndjson` | Real KubeVirt `gen=2` VMI `v3` (`SlotName="n1"`, `owner="u1"`) observed `Running` and deleted (`VMIDelete("v3")`) -> cold-historical same-name `v1` (`SlotName="n1"`, `gen=1`, `!everActive`) and distinct-name `v2` (`SlotName="n2"`, `gen=1`, `!everActive`) VMI `Failed` callbacks suppressed via `HasConfirmedCurrentGenVMI` without `DEGRADED/Failed` |
| `traces/informer_12_confirmed_vmi_reused_name_cold_historical_pod_suppressed.ndjson` | Real KubeVirt `gen=2` VMI `v3` (`SlotName="n1"`, `owner="u1"`) observed `Running` and deleted (`VMIDelete("v3")`) -> cold-historical same-name `v1` (`SlotName="n1"`, `gen=1`, `!everActive`) and distinct-name `v2` (`SlotName="n2"`, `gen=1`, `!everActive`) `virt-launcher` Pod `Failed` callbacks suppressed via `HasConfirmedCurrentGenVMI` without `DEGRADED/Failed` |
| `traces/informer_13_unknown_active_uid_cold_vmi_emits_degraded.ndjson` | Standard KubeVirt v1.4.0 VM at `gen=2` with unknown active UID (no `gen>=2` owned VMI observed, `~HasConfirmedCurrentGenVMI`) -> `v1` (`gen=1`, `!everActive`) first VMI `Failed` immediately emits `DEGRADED/Failed` |
| `traces/informer_14_unknown_active_uid_cold_pod_emits_degraded.ndjson` | Standard KubeVirt v1.4.0 VM at `gen=2` with unknown active UID (no `gen>=2` owned VMI observed, `~HasConfirmedCurrentGenVMI`) -> `pod-1` (`v1`, `gen=1`, `!everActive`) first `virt-launcher` Pod `Failed` immediately emits `DEGRADED/Failed` |
| `traces/informer_15_first_vmi_running_before_launcher_gen2.ndjson` | First VMI `v1` observed `Running` at `t0` (`inTime=1`) followed 1s later by child `pod-1` `Running` at `t1` (`inTime=2`) at `vmGen=2` (`vmiTime["v1"]=1 < podTime["v1"]=2`, `CanSplitTime("v1")`) without `DEGRADED/Failed` |
| `traces/informer_16_first_vmi_running_before_launcher_gen1_failed.ndjson` | First VMI `v1` observed `Running` at `t0` (`inTime=1`) followed 1s later by child `pod-1` `Running` at `t1` (`inTime=2`) at `vmGen=1`, followed by `v1` VMI & Pod `Failed` emitting `DEGRADED/Failed` |
| `traces/informer_17_first_vmi_running_before_launcher_gen3.ndjson` | Gen-3 (`vmGen=3`, `canonGen >= 3`) first VMI `v1` observed `Running` at `t0` (`inTime=1`) followed 1s later by child `pod-1` `Running` at `t1` (`inTime=2`, `vmiTime["v1"]=1 < podTime["v1"]=2`, `CanSplitTime("v1")`) without `DEGRADED/Failed` |
| `traces/informer_18_first_vmi_running_before_launcher_gen3_failed.ndjson` | Gen-3 (`vmGen=3`) first VMI `v1` observed `Running` at `t0` (`inTime=1`) + child `pod-1` `Running` at `t1` (`inTime=2`), followed by `v1` VMI & Pod `Failed` emitting `DEGRADED/Failed` |
| `traces/informer_19_first_launcher_before_vmi_gen3.ndjson` | Gen-3 (`vmGen=3`) child `pod-1` arrives `Running` FIRST at `t1` (`podTime["v1"]=2`), followed by parent VMI `v1` at `t0` (`vmiTime["v1"]=1`) `"Pending" -> "Running"` backfilling `podOwner["v1"]="u1"` without `DEGRADED/Failed` |
| `traces/informer_20_same_uid_running_vmi_gen_bump_healthy.ndjson` | KubeVirt v1.4.0 same-UID `Running` VMI `v1` (`t0`, `gen=1`) + child `pod-1` (`t1`, creation `gen=1`) -> VM bumps `1 -> 2` -> `v1` updates in-place `Running -> Running` (`vmiGen["v1"]=2` while `podGen["v1"]=1`) without `DEGRADED/Failed` |
| `traces/informer_21_same_uid_running_vmi_gen_bump_launcher_then_vmi_failed.ndjson` | Same-UID `Running` VMI `v1` in-place bump `1 -> 2` with existing creation-gen-1 `pod-1` (`t1`) -> subsequent `pod-1` (`inGen=1`) `Failed` followed by `v1` (`inGen=2`) `Failed`, emitting `DEGRADED/Failed` |
| `traces/informer_22_same_uid_running_vmi_gen_bump_cold_pod_and_vmi_then_pod_failed.ndjson` | Same-UID `Running` VMI `v1` in-place bump `1 -> 2` before pod observation -> cold arrival of existing creation-gen-1 `pod-1` `Running` (`t1`, `podGen["v1"]=1 < vmiGen["v1"]=2`) -> subsequent `v1` (`inGen=2`) `Failed` then `pod-1` (`inGen=1`) `Failed`, emitting `DEGRADED/Failed` |
| `traces/informer_23_same_uid_running_vmi_gen_bump_to_gen3.ndjson` | Bounded multi-step in-place generation updates `1 -> 2 -> 3` on same-UID `Running` VMI `v1` (`vmiGen["v1"]=3`) while existing `virt-launcher` `pod-1` (`t1`) retains creation-time `podGen["v1"]=1` |
| `traces/informer_24_first_vmi_bucket2_same_uid_running_gen_bump_healthy.ndjson` | First VMI `v1` and `pod-1` created after `baseTime` (`vmiTime["v1"]=2, podTime["v1"]=2`) -> VM bumps `1 -> 2` -> `v1` updates in-place `Running -> Running` (`vmiGen["v1"]=2, podGen["v1"]=1`) without `DEGRADED/Failed` |
| `traces/informer_25_replacement_v2_split_same_uid_running_gen_bump_healthy.ndjson` | `v1` deleted (`SlotRetired("v1")`), replacement VMI `v2` `Running` (`vmiTime["v2"]=1`) + child `pod-2` `Running` (`podTime["v2"]=2`) -> VM bumps `1 -> 2` -> `v2` updates in-place `Running -> Running` (`vmiGen["v2"]=2, podGen["v2"]=1`) without `DEGRADED/Failed` |
| `traces/informer_26_replacement_v2_bucket2_same_uid_gen_bump_failed.ndjson` | `v1` deleted, replacement VMI `v2` and `pod-2` at bucket `2` (`vmiTime["v2"]=2, podTime["v2"]=2`) -> same-UID `Running` gen bump `1 -> 2` -> `pod-2` (`inGen=1`) `Failed` then `v2` (`inGen=2`) `Failed` emitting `DEGRADED/Failed` |
| `traces/informer_27_replacement_v2_running_before_launcher_gen3.ndjson` | Gen-3 (`vmGen=3`) `v1` deleted -> replacement VMI `v2` observed `Running` at `t0` (`vmiTime["v2"]=1`) followed 1s later by child `pod-2` `Running` at `t1` (`podTime["v2"]=2`, `CanSplitTime("v2")`) without `DEGRADED/Failed` |
| `traces/informer_28_replacement_v2_running_before_launcher_gen3_failed.ndjson` | Gen-3 (`vmGen=3`) `v1` deleted -> replacement VMI `v2` `Running` (`vmiTime["v2"]=1`) + child `pod-2` `Running` (`podTime["v2"]=2`), followed by `v2` VMI & `pod-2` `Failed` emitting `DEGRADED/Failed` |
| `traces/informer_29_replacement_v2_launcher_before_vmi_gen3.ndjson` | Gen-3 (`vmGen=3`) `v1` deleted -> replacement child `pod-2` arrives `Running` FIRST at `t1` (`podTime["v2"]=2`) before parent VMI `v2` at `t0` (`vmiTime["v2"]=1`) `"Pending" -> "Running"` backfilling `podOwner["v2"]="u1"` without `DEGRADED/Failed` |
| `traces/informer_30_retired_v1_same_uid_gen_bump_restart_v2_gen3.ndjson` | VMI-first `v1`/`pod-1` `Running` at `gen=1`, bucket `1` (`vmiTime["v1"]=1, podTime["v1"]=1`) -> VM bumps `1 -> 2` + same-UID `v1` bumps `1 -> 2` while `pod-1` retains creation `podGen["v1"]=1` -> `LauncherPodDelete("v1")` & `VMIDelete("v1")` (`CleanRetiredV1` with `podGen["v1"] <= vmiGen["v1"]`) -> VM bumps to `gen=3` -> replacement `v2` and `pod-2` arrive `Running` at `gen=3`, bucket `2` (`vmiTime["v2"]=2, podTime["v2"]=2`) without `DEGRADED/Failed` |
| `traces/informer_31_retired_v1_same_uid_gen_bump_vmi_first_delete_v2_gen3_failed.ndjson` | VMI-first split-timestamp `v1` (`vmiTime["v1"]=1`) + `pod-1` (`podTime["v1"]=2`) at `gen=1` -> same-UID `v1` bump `1 -> 2` (`podGen["v1"]=1 < vmiGen["v1"]=2`) -> reverse delete order `VMIDelete("v1")` then `LauncherPodDelete("v1")` -> VM bumps to `gen=3` -> replacement `v2` + `pod-2` `Running` at `gen=3`, bucket `2` -> `v2` & `pod-2` `Failed` emitting `DEGRADED/Failed` |
| `traces/informer_32_retired_v1_bucket2_same_uid_gen_bump_restart_v2_gen3.ndjson` | VMI-first post-baseline bucket-2 `v1`/`pod-1` (`vmiTime["v1"]=2, podTime["v1"]=2`) at `gen=1` -> same-UID `v1` bump `1 -> 2` (`podGen["v1"]=1 < vmiGen["v1"]=2`) -> `LauncherPodDelete("v1")` & `VMIDelete("v1")` -> VM bumps to `gen=3` -> replacement `v2` and `pod-2` arrive `Running` at `gen=3`, bucket `2` without `DEGRADED/Failed` |
| `traces/informer_33_retired_v1_pod_first_bucket1_same_uid_gen_bump_restart_v2_gen3.ndjson` | Pod-first (`podSeq["v1"]=1, vmiSeq["v1"]=2`) bucket-1 `pod-1`/`v1` (`vmiTime["v1"]=1, podTime["v1"]=1`, backfilling `podOwner["v1"]="u1"`) at `gen=1` -> same-UID `v1` bump `1 -> 2` -> `LauncherPodDelete("v1")` & `VMIDelete("v1")` (`{vmiSeq["v1"], podSeq["v1"]} = {1, 2}`) -> VM bumps to `gen=3` -> Pod-first (`podSeq["v2"]=3, vmiSeq["v2"]=4`) replacement `pod-2` then `v2` arrive `Running` at `gen=3`, bucket `2` without `DEGRADED/Failed` |
| `traces/informer_34_retired_v1_pod_first_bucket2_same_uid_gen_bump_restart_v2_gen3_failed.ndjson` | Pod-first (`podSeq["v1"]=1, vmiSeq["v1"]=2`) post-baseline bucket-2 `pod-1`/`v1` (`vmiTime["v1"]=2, podTime["v1"]=2`) at `gen=1` -> same-UID `v1` bump `1 -> 2` -> VMI-first delete `VMIDelete("v1")` then `LauncherPodDelete("v1")` -> VM bumps to `gen=3` -> replacement `v2` + `pod-2` `Running` at `gen=3`, bucket `2` -> `v2` & `pod-2` `Failed` emitting `DEGRADED/Failed` |

```bash
bunx everystate@0.4.6 -workers auto -config InformerRuntimeOwnership.cfg InformerRuntimeOwnership.tla
for f in traces/informer_01_same_gen_replacement_launcher_first.ndjson \
         traces/informer_02_deferred_disproved.ndjson \
         traces/informer_03_r3_recreate_unverified_high_gen.ndjson \
         traces/informer_04_r3_launcher_before_vmi_cold_historical.ndjson \
         traces/informer_05_vm_callback_stale_and_fatal.ndjson \
         traces/informer_06_pending_vmi_confirms_ownership.ndjson \
         traces/informer_07_name_reuse_distinct_uid_no_false_deferral.ndjson \
         traces/informer_08_pending_vmi_earlier_than_launcher_confirms_ownership.ndjson \
         traces/informer_09_pending_vmi_with_ip_earlier_than_launcher_confirms.ndjson \
         traces/informer_10_pending_vmi_foreign_owner_earlier_than_launcher_flushes.ndjson \
         traces/informer_11_confirmed_vmi_reused_name_cold_historical_vmi_suppressed.ndjson \
         traces/informer_12_confirmed_vmi_reused_name_cold_historical_pod_suppressed.ndjson \
         traces/informer_13_unknown_active_uid_cold_vmi_emits_degraded.ndjson \
         traces/informer_14_unknown_active_uid_cold_pod_emits_degraded.ndjson \
         traces/informer_15_first_vmi_running_before_launcher_gen2.ndjson \
         traces/informer_16_first_vmi_running_before_launcher_gen1_failed.ndjson \
         traces/informer_17_first_vmi_running_before_launcher_gen3.ndjson \
         traces/informer_18_first_vmi_running_before_launcher_gen3_failed.ndjson \
         traces/informer_19_first_launcher_before_vmi_gen3.ndjson \
         traces/informer_20_same_uid_running_vmi_gen_bump_healthy.ndjson \
         traces/informer_21_same_uid_running_vmi_gen_bump_launcher_then_vmi_failed.ndjson \
         traces/informer_22_same_uid_running_vmi_gen_bump_cold_pod_and_vmi_then_pod_failed.ndjson \
         traces/informer_23_same_uid_running_vmi_gen_bump_to_gen3.ndjson \
         traces/informer_24_first_vmi_bucket2_same_uid_running_gen_bump_healthy.ndjson \
         traces/informer_25_replacement_v2_split_same_uid_running_gen_bump_healthy.ndjson \
         traces/informer_26_replacement_v2_bucket2_same_uid_gen_bump_failed.ndjson \
         traces/informer_27_replacement_v2_running_before_launcher_gen3.ndjson \
         traces/informer_28_replacement_v2_running_before_launcher_gen3_failed.ndjson \
         traces/informer_29_replacement_v2_launcher_before_vmi_gen3.ndjson \
         traces/informer_30_retired_v1_same_uid_gen_bump_restart_v2_gen3.ndjson \
         traces/informer_31_retired_v1_same_uid_gen_bump_vmi_first_delete_v2_gen3_failed.ndjson \
         traces/informer_32_retired_v1_bucket2_same_uid_gen_bump_restart_v2_gen3.ndjson \
         traces/informer_33_retired_v1_pod_first_bucket1_same_uid_gen_bump_restart_v2_gen3.ndjson \
         traces/informer_34_retired_v1_pod_first_bucket2_same_uid_gen_bump_restart_v2_gen3_failed.ndjson; do
  bunx everystate@0.4.6 conform -config InformerRuntimeOwnership.cfg -trace "$f" InformerRuntimeOwnership.tla
done
```
