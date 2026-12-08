# InformerRuntimeOwnership Trace Schema & Go Integration Guide

This document defines the 1:1 NDJSON trace contract between `InformerRuntimeOwnership.tla` and `pkg/k8s.ClusterSyncer` (`pkg/trace.Recorder`) for `everystate conform` verification.

## 1. Model & Trace Overview

```mermaid
flowchart LR
    CB["Informer Callbacks (VM / VMI / LauncherPod)"] --> RT["vmRuntimeState Update + Pending/Running Backfill"]
    RT --> SEQ["UID-Isolated FirstSeq(v) (vmiSeq[v], podSeq[v]; never cross-UID SlotName)"]
    SEQ --> EVAL["Immediate Supersession Check (OwnerUID -> Gen -> Time -> ActiveVMI -> IP -> Seq)"]
    EVAL -->|"Superseded"| DROP["Suppress DEGRADED"]
    EVAL -->|"Unverified Running Pod (podGen <= vmGen, !vmiObserved)"| DEFER["Store in pendingFailures"]
    EVAL -->|"Not Superseded & Not Deferrable"| EMIT["Emit DEGRADED / Failed"]
    RT --> REEVAL["Re-evaluate pendingFailures on Every Callback (incl. Pending VMI)"]
    REEVAL -->|"Confirmed Owner (Pending/Running VMI + Live Pod) or VM Deleted"| CLEAR["Discard Pending Entry"]
    REEVAL -->|"Still Deferrable"| KEEP["Keep in pendingFailures"]
    REEVAL -->|"Disproved (Foreign/Unknown Owner, Pod Gone/Failed, Stale)"| FLUSH["Flush & Emit DEGRADED / Failed"]
```

### Bounded Constants (`InformerRuntimeOwnership.cfg`) & Fixed `SlotName` Mapping

| Constant / Operator | Configured Value | Meaning in Go `ClusterSyncer` |
|---|---|---|
| `OwnerUIDs` | `{"u1", "u2"}` | Canonicalized non-empty `VirtualMachine` `metadata.uid` values (`"none"` = unset on VM, `"unknown"` = missing `ownerReferences` on VMI/Pod) |
| `VMIs` | `{"v1", "v2", "v3"}` | Canonicalized distinct VMI instance identities (`vmiUID`, or fallback `vmiName` only when `vmiUID == ""`; `"none"` = unset `status.vmiUID`) |
| `SlotName(v)` | `"v1" \|-> "n1"`, `"v2" \|-> "n2"`, `"v3" \|-> "n1"` | Models VMI name reuse across distinct UIDs (`"v1"` and `"v3"` share reused VMI name `"n1"` while `"v2"` represents distinct VMI name `"n2"` control) |
| `IPs` | `{"ip1", "ip2"}` | Canonicalized workload IPv4 addresses (`"none"` = empty IP slice, e.g. unset on `"Pending"` VMI) |
| `MaxGen` | `3` | Bounded generation rank (`0` = missing generation label/annotation, `1` = older generation, `2` = current generation, `3` = stale higher generation `> vmGeneration`, e.g. `12 > 2`) |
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

---

## 2. NDJSON Observation Format

Each trace file is newline-delimited JSON (`pkg/trace.Observation`), one JSON object per line:

1. **Line 1 (Initial State Snapshot):** Contains only `"state"` (omit `"action"` and `"params"`), matching `Init` across all 3 VMI slots `{"v1", "v2", "v3"}`.
2. **Lines 2..N (Callback Steps):** Each line records `"action"`, `"params"` (omitted for 0-argument `VMDelete`), and `"state"` after `ClusterSyncer` finishes processing the callback (including any `pendingFailures` discard/flush and `BatchObserver` emission).

### Initial Observation Example

```json
{"state":{"vmPresent":false,"vmDeleted":false,"vmUID":"none","vmGen":0,"vmMaxGen":0,"vmDesiredIP":"none","activeVMI":"none","staleActiveVMIs":[],"vmiObserved":{"v1":false,"v2":false,"v3":false},"vmiPhase":{"v1":"Absent","v2":"Absent","v3":"Absent"},"vmiOwner":{"v1":"unknown","v2":"unknown","v3":"unknown"},"vmiGen":{"v1":0,"v2":0,"v3":0},"vmiIP":{"v1":"none","v2":"none","v3":"none"},"vmiTime":{"v1":0,"v2":0,"v3":0},"vmiSeq":{"v1":0,"v2":0,"v3":0},"everActiveVMI":{"v1":false,"v2":false,"v3":false},"podPhase":{"v1":"Absent","v2":"Absent","v3":"Absent"},"podOwner":{"v1":"unknown","v2":"unknown","v3":"unknown"},"podGen":{"v1":0,"v2":0,"v3":0},"podIP":{"v1":"none","v2":"none","v3":"none"},"podTime":{"v1":0,"v2":0,"v3":0},"podSeq":{"v1":0,"v2":0,"v3":0},"everActivePod":{"v1":false,"v2":false,"v3":false},"nextSeq":0,"pendingFailures":[],"emittedDegraded":false,"emittedFatalVM":false}}
```

---

## 3. Actions, Parameter Signatures & `"Pending"` VMI Semantics

| TLA+ Action | Go `ClusterSyncer` Entry Point | JSON `params` Array | Parameter Types & Allowed Values |
|---|---|---|---|
| `VMUpsert` | `onVMUpsert` / `HandleVMUpsert` | `[inUID, inGen, inDesiredIP, inActiveVMI, fatalStatus]` | `inUID`: `"u1" \| "u2"`<br>`inGen`: `1..3`<br>`inDesiredIP`: `"ip1" \| "ip2"`<br>`inActiveVMI`: `"none" \| "v1"`<br>`fatalStatus`: `bool` (`isFatalVMStatusString(detail)`) |
| `VMDelete` | `onVMDelete` / `HandleVMDelete` | *(omit `params` field; pass `Params: nil`)* | Zero parameters (`json:"params,omitempty"` omits `"params"`) |
| `VMIUpsert` | `onVMIUpsert` / `HandleVMIUpsert` | `[v, inOwner, inGen, inIP, inTime, inPhase]` | `v`: `"v1" \| "v2" \| "v3"`<br>`inOwner`: `"u1" \| "u2" \| "unknown"`<br>`inGen`: `1..3`<br>`inIP`: `"ip1" \| "ip2" \| "none"`<br>`inTime`: `1..2`<br>`inPhase`: `"Pending" \| "Running" \| "Failed"` |
| `VMIDelete` | `onVMIDelete` / `HandleVMIDelete` | `[v]` | `v`: `"v1" \| "v2" \| "v3"` |
| `LauncherPodUpsert` | `onLauncherPodUpsert` / `HandlePodUpsert` | `[v, inOwner, inGen, inIP, inTime, inPhase]` | `v`: `"v1" \| "v2" \| "v3"` (parent VMI slot)<br>`inOwner`: `"unknown"` (or known `vmiOwner[v]`)<br>`inGen`: `0..3`<br>`inIP`: `"ip1" \| "ip2"`<br>`inTime`: `1..2`<br>`inPhase`: `"Running" \| "Failed"` |
| `LauncherPodDelete` | `onLauncherPodDelete` / `HandlePodDelete` | `[v]` | `v`: `"v1" \| "v2" \| "v3"` (parent VMI slot) |

### `"Pending"` vs `"Running"` VMI Phase Handling

Matching `pkg/k8s/informer_policy.go:51,128,230-237`, `pkg/k8s/informer_launcher_policy.go`, and `pkg/k8s/informer_runtime_handlers.go`:

1. **Allowed VMI Transitions & IP Values:**
   - `Absent -> Pending`, `Absent -> Running`, `Absent -> Failed`
   - `Pending -> Running`, `Pending -> Failed`, `Pending -> Deleted` (`VMIDelete`)
   - `Running -> Failed`, `Running -> Deleted` (`VMIDelete`)
   - When `inPhase == "Pending"`, `inIP` may be `"none"` (empty `status.interfaces`, even when `podSeq[v] > 0`) or a valid IP matching `podIP[v]` when `podSeq[v] > 0` (`inIP # "none" => inIP = podIP[v]`). When `inPhase == "Running"`, `inIP` must be in `{"ip1", "ip2"}`.
2. **Ownership Confirmation & Backfill on `"Pending"`:**
   - A `"Pending"` VMI sets `vmiObserved[v] = true`, `vmiPhase[v] = "Pending"`, `everActiveVMI[v] = true`, allocates `vmiSeq[v]` on first observation, and is included in `LivePhases == {"Pending", "Running"}` (`rt.vmis`).
   - If a live (`Running`) launcher pod already exists for `v` with `podOwner[v] == "unknown"` (or `podGen[v] == 0`), `VMIUpsert(..., "Pending")` backfills `podOwner[v] = effOwner` and `podGen[v] = effGen` **before** re-evaluating `pendingFailures`.
   - Consequently, when a replacement launcher pod arrives `Running` first (`owner = "unknown"`) and defers an old VMI failure, the parent VMI arriving `"Pending"` with `owner = vmUID` immediately confirms ownership on the live replacement runtime and clears `pendingFailures` without emitting `DEGRADED/Failed` (`trace_06`). Conversely, if `"Pending"` reveals `owner != vmUID` (or `owner == "unknown"`), `vmiObserved[v]` becomes `true`, `CandidatePodDefersFailureIn` ceases to hold, and `pendingFailures` flushes to `DEGRADED/Failed`.
3. **Preserved `"Pending"` vs `"Running"` Semantic Distinction:**
   - `summarizeVMRuntimeLocked` keeps aggregate status `WORKLOAD_STATUS_PROVISIONING` until at least one VMI is `"Running"`.
   - A `"Pending"` VMI does **not** satisfy `Running`-only IP-healthy checks (`entryHealthyDesired` in `VMIEntrySupersedesIn` lines 129-130, `UnobservedPodSupersededByRunningVMIIn` line 179, or `StepFalseDegraded` VMI-only branch line 308).
   - A `"Pending"` VMI with `vmiIP[v] == "none"` does **not** satisfy non-empty `vmDesiredIP` checks in `IsActiveVMITrustworthyIn`.

> [!IMPORTANT]
> `everystate conform` rejects `"params": []` on 0-parameter TLA+ operators. Always leave `Observation.Params = nil` when recording `VMDelete` so `encoding/json` omits `"params"`. For duplicate K8s informer callbacks that do not change any canonicalized state field or emit an observation, either skip recording the duplicate no-op in the trace adapter or pass `-stutter` to `everystate conform`.

---

## 4. State Fields & Types

All 27 runtime fields below map 1:1 to `vmRuntimeState` + `BatchObserver` outputs (`auditViolation` is an internal TLA+ invariant latch left omitted/unconstrained in JSON traces):

| JSON Field | JSON Type | Initial Value | Go `ClusterSyncer` Source |
|---|---|---|---|
| `vmPresent` | `bool` | `false` | `rt.vmPresent` |
| `vmDeleted` | `bool` | `false` | `rt.vmDeleted` |
| `vmUID` | `string` | `"none"` | Canonicalized `rt.vmUID` (`""` -> `"none"`) |
| `vmGen` | `int` | `0` | Canonicalized `rt.vmGeneration` (`0..3`) |
| `vmMaxGen` | `int` | `0` | Highest canonical `inGen` delivered to `onVMUpsert` for current `rt.vmUID` (resets on new `vmUID`) |
| `vmDesiredIP` | `string` | `"none"` | Canonicalized primary `rt.desiredIPs` (`nil`/`[]` -> `"none"`) |
| `activeVMI` | `string` | `"none"` | Canonicalized `rt.activeVMIUID` / fallback `rt.activeVMIName` (`""` -> `"none"`) |
| `staleActiveVMIs` | `[]string` | `[]` | Sorted canonical VMI slots in `rt.staleActiveVMIUIDs` (or UID-less `rt.staleActiveVMINames`) |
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
   - Key both VMIs and `virt-launcher` pods primarily by non-empty `vmiUID` (`key := vmiUID`; fall back to `key = vmiName` **only** when `vmiUID == ""`). Never merge two distinct non-empty `vmiUID` values onto the same slot even when their `vmiName` is identical.
   - Track each assigned slot's `vmiName` (`slotNameBySlot map[string]string`) and live status (`isSlotRetired(slot)` = `vmiPhase[slot] != "Pending" && vmiPhase[slot] != "Running" && podPhase[slot] != "Pending" && podPhase[slot] != "Running"`):
     - **1st distinct VMI key:** assign `"v1"` (`SlotName("v1") = "n1"`).
     - **2nd distinct VMI key:** assign `"v2"` (`SlotName("v2") = "n2"` — distinct-name control / intermediate candidate launcher slot). Note: in `InformerRuntimeOwnership.tla`, `"v3"` requires `SlotRetired("v1") /\ SlotUsed("v2")`, so the 2nd distinct VMI identity in chronological (`seq`) order always takes `"v2"` and the 3rd distinct VMI identity takes `"v3"`.
     - **3rd distinct VMI key:** assign `"v3"` (`SlotName("v3") = "n1"` — reused-name VMI slot after `"v1"` retires).
   - **Why this maps same-name reused UIDs to `"v1"`/`"v3"` and distinct-name UID to `"v2"` cleanly:**
     In any cross-UID name-reuse ordering scenario (`trace_07` and `TestIndependentR5RetiredLauncherSequence`), the retired VMI/launcher with name `"n1"` arrives first (`seq = 1` -> `"v1"`, `SlotName = "n1"`), the competing unverified candidate launcher with distinct name `"n2"` (or intermediate UID) arrives second (`seq = 2` -> `"v2"`, `SlotName = "n2"`), and the current VMI reusing name `"n1"` arrives third (`seq = 3` -> `"v3"`, `SlotName = "n1"`). Thus same-name reused UIDs land on `"v1"` and `"v3"` (`SlotName = "n1"`) while the distinct-name candidate lands on `"v2"` (`SlotName = "n2"`).
3. **IPs (`"ip1"`, `"ip2"`, `"none"`):** Map primary IPv4 strings in order of first appearance (`first -> "ip1"`, `second -> "ip2"`). Map empty IP slice (`len(ips) == 0 || ips[0] == ""`, such as a `"Pending"` VMI before IP assignment) to `"none"`.
4. **Generations (`0..3`):**
   - `rawGen <= 0` -> `0`.
   - `1` -> `1`, `2` -> `2`, `rawGen >= 3` -> `3` (or preserve `<, ==, >` rank against `rt.vmGeneration`).
5. **Creation Timestamps (`1..2`):** If `a.baseTime` is unset or a callback carries an earlier non-zero `creationTimestamp` than `a.baseTime` before any rank-`2` event (or initialize `baseTime` to the earliest timestamp in the test), map timestamps `<= baseTime` to `1` and timestamps strictly `.After(baseTime)` to `2`. Unobserved slots keep `0`.

---

## 6. Critical Go `ClusterSyncer` Requirements (`r3`–`r5`)

### 6.1 UID-Isolated Runtime Ordering & Active History (`r5` Block Fix)
1. **`firstActiveRuntimeSeq` (`pkg/k8s/informer_state.go`):**
   When `vmiKey != ""` (a non-empty VMI UID is known), compute the earliest sequence **strictly** from UID-scoped maps (`rt.vmiSeqByKey[vmiKey]`, `rt.podSeqByVMIKey[vmiKey]`, and `rt.podSeqByKey[podKey]`). **Never** include `rt.podSeqByVMIName[vmiName]` when `vmiKey != ""`! Only consult `rt.podSeqByVMIName[vmiName]` when `vmiKey == ""` (UID-less fallback records). Otherwise, an earlier deleted launcher pod `(uid-1, name "n1", seq=1)` pollutes `FirstSeq` of a newer VMI `(uid-3, name "n1", seq=3)` down to `1`, causing an older unverified launcher `(uid-2, seq=2)` to falsely defer `uid-3`'s failure (`2 > 1`).
2. **UID-Isolated `everActiveVMI` (`pkg/k8s/informer_runtime_handlers.go` & `pkg/k8s/informer_trace.go`):**
   Similarly, when `vmiKey != ""` (`u.GetUID() != ""` / `pod.vmiUID != ""`), evaluate `wasEverActive` and trace `everActiveVMI[slot]` from `rt.everActiveVMI[vmiKey]` (and UID-matched active launcher pods), consulting `rt.everActiveVMIName[name]` **only** when `vmiKey == ""`.

### 6.2 `"Pending"` Parent VMI Ownership Confirmation (`r5` Block Fix)
In `onVMIUpsert` (`pkg/k8s/informer_runtime_handlers.go`), non-terminal `"Pending"` VMIs already store `rt.vmiMetaByKey[vmiKey]`, backfill `pod.ownerVMUID` / `pod.vmGen` on matching `rt.launcherPods`, insert into `rt.vmis[vmiKey]`, and run `reevaluatePendingFailuresLocked`. Ensure `pkg/k8s/informer_trace.go` records `"Pending"` VMI observations with normalized phase `"Pending"` and `"none"` (or assigned IP) against the updated 3-slot `InformerRuntimeOwnership.tla`, and include live Go conform tests for both `"Pending"` ownership confirmation (`trace_06`) and 3-UID name reuse without false deferral (`trace_07`).

---

## 7. Canonical Trace Suite & Verification Commands

| Trace File | Scenario Verified |
|---|---|
| `trace_01_same_gen_replacement_launcher_first.ndjson` | Same-gen replacement launcher arrives `Running` (`unknown` owner) before old VMI fails -> deferred -> replacement VMI `Running` confirms `u1` -> resolved without `DEGRADED` |
| `trace_02_deferred_disproved.ndjson` | Same-gen candidate launcher defers old VMI failure -> candidate VMI reveals foreign owner `u2` -> flushed immediately to `DEGRADED/Failed` |
| `trace_03_r3_recreate_unverified_high_gen.ndjson` | Stale higher-gen (`gen=3 > vmGen=2`) unverified launcher pod never defers or masks current recreated VM (`u2`) failure |
| `trace_04_r3_launcher_before_vmi_cold_historical.ndjson` | Launcher pod active & deleted at `gen=1` before VM bumps to `gen=2` marks runtime `everActive` so `gen=1` VMI failure is not suppressed as cold-historical |
| `trace_05_vm_callback_stale_and_fatal.ndjson` | Stale lower-gen `VMUpsert` never downgrades `vmGen`/`vmDesiredIP`/`activeVMI`; fatal VM printableStatus sets `emittedFatalVM` |
| `trace_06_pending_vmi_confirms_ownership.ndjson` | Candidate launcher arrives `Running` (`unknown` owner), `v1` failure deferred, parent VMI `v2` arrives `"Pending"` (`ip="none"`, `owner="u1"`) confirming ownership and clearing `pendingFailures` without `DEGRADED/Failed`, then transitions `"Pending" -> "Running"` |
| `trace_07_name_reuse_distinct_uid_no_false_deferral.ndjson` | `v1` (`SlotName="n1"`, `seq=1`) launcher arrives & deletes, unverified launcher `v2` (`SlotName="n2"`, `seq=2`, `t=1`) arrives `Running`, current VMI `v3` reusing `SlotName="n1"` (`seq=3`, `t=1`) arrives `Running` then `Failed` -> UID-isolated `FirstSeq("v3")=3 > podSeq("v2")=2` emits `DEGRADED/Failed` immediately (NOT deferred) |

```bash
bunx everystate@0.4.6 -workers auto InformerRuntimeOwnership.tla
for f in trace_01_same_gen_replacement_launcher_first.ndjson \
         trace_02_deferred_disproved.ndjson \
         trace_03_r3_recreate_unverified_high_gen.ndjson \
         trace_04_r3_launcher_before_vmi_cold_historical.ndjson \
         trace_05_vm_callback_stale_and_fatal.ndjson \
         trace_06_pending_vmi_confirms_ownership.ndjson \
         trace_07_name_reuse_distinct_uid_no_false_deferral.ndjson; do
  bunx everystate@0.4.6 conform -config InformerRuntimeOwnership.cfg -trace "$f" InformerRuntimeOwnership.tla
done
```
