# InformerRuntimeOwnership Trace Schema & Go Integration Guide

This document defines the 1:1 NDJSON trace contract between `InformerRuntimeOwnership.tla` and `pkg/k8s.ClusterSyncer` (`pkg/trace.Recorder`) for `everystate conform` verification.

## 1. Model & Trace Overview

```mermaid
flowchart LR
    CB["Informer Callbacks (VM / VMI / LauncherPod)"] --> RT["vmRuntimeState Update + Backfill"]
    RT --> EVAL["Immediate Supersession Check (OwnerUID -> Gen -> Time -> ActiveVMI -> IP -> Seq)"]
    EVAL -->|"Superseded"| DROP["Suppress DEGRADED"]
    EVAL -->|"Unverified Running Pod (podGen <= vmGen, !hasVmiMeta)"| DEFER["Store in pendingFailures"]
    EVAL -->|"Not Superseded & Not Deferrable"| EMIT["Emit DEGRADED / Failed"]
    RT --> REEVAL["Re-evaluate pendingFailures on Every Callback"]
    REEVAL -->|"Confirmed Owner Supersedes or VM Deleted"| CLEAR["Discard Pending Entry"]
    REEVAL -->|"Still Deferrable"| KEEP["Keep in pendingFailures"]
    REEVAL -->|"Disproved (Foreign/Unknown Owner, Pod Gone/Failed, Stale)"| FLUSH["Flush & Emit DEGRADED / Failed"]
```

### Bounded Constants (`InformerRuntimeOwnership.cfg`)

| Constant | Configured Value | Meaning in Go `ClusterSyncer` |
|---|---|---|
| `OwnerUIDs` | `{"u1", "u2"}` | Canonicalized non-empty `VirtualMachine` `metadata.uid` values (`"none"` = unset on VM, `"unknown"` = missing `ownerReferences` on VMI/Pod) |
| `VMIs` | `{"v1", "v2"}` | Canonicalized VMI instance keys (`vmiUID` or fallback `vmiName`; `"none"` = unset `status.vmiUID`) |
| `IPs` | `{"ip1", "ip2"}` | Canonicalized workload IPv4 addresses (`"none"` = empty IP slice) |
| `MaxGen` | `3` | Bounded generation rank (`0` = missing generation label/annotation, `1` = older generation, `2` = current generation, `3` = stale higher generation `> vmGeneration`, e.g. `12 > 2`) |

---

## 2. NDJSON Observation Format

Each trace file is newline-delimited JSON (`pkg/trace.Observation`), one JSON object per line:

1. **Line 1 (Initial State Snapshot):** Contains only `"state"` (omit `"action"` and `"params"`), matching `Init`.
2. **Lines 2..N (Callback Steps):** Each line records `"action"`, `"params"` (omitted for 0-argument `VMDelete`), and `"state"` after `ClusterSyncer` finishes processing the callback (including any `pendingFailures` flush/discard and `BatchObserver` emission).

### Initial Observation Example

```json
{"state":{"vmPresent":false,"vmDeleted":false,"vmUID":"none","vmGen":0,"vmMaxGen":0,"vmDesiredIP":"none","activeVMI":"none","staleActiveVMIs":[],"vmiObserved":{"v1":false,"v2":false},"vmiPhase":{"v1":"Absent","v2":"Absent"},"vmiOwner":{"v1":"unknown","v2":"unknown"},"vmiGen":{"v1":0,"v2":0},"vmiIP":{"v1":"none","v2":"none"},"vmiTime":{"v1":0,"v2":0},"vmiSeq":{"v1":0,"v2":0},"everActiveVMI":{"v1":false,"v2":false},"podPhase":{"v1":"Absent","v2":"Absent"},"podOwner":{"v1":"unknown","v2":"unknown"},"podGen":{"v1":0,"v2":0},"podIP":{"v1":"none","v2":"none"},"podTime":{"v1":0,"v2":0},"podSeq":{"v1":0,"v2":0},"everActivePod":{"v1":false,"v2":false},"nextSeq":0,"pendingFailures":[],"emittedDegraded":false,"emittedFatalVM":false}}
```

---

## 3. Actions & Parameter Signatures

| TLA+ Action | Go `ClusterSyncer` Entry Point | JSON `params` Array | Parameter Types & Allowed Values |
|---|---|---|---|
| `VMUpsert` | `onVMUpsert` / `HandleVMUpsert` | `[inUID, inGen, inDesiredIP, inActiveVMI, fatalStatus]` | `inUID`: `"u1" \| "u2"`<br>`inGen`: `1..3`<br>`inDesiredIP`: `"ip1" \| "ip2"`<br>`inActiveVMI`: `"none" \| "v1"`<br>`fatalStatus`: `bool` (`isFatalVMStatusString(detail)`) |
| `VMDelete` | `onVMDelete` / `HandleVMDelete` | *(omit `params` field; pass `Params: nil`)* | Zero parameters (`json:"params,omitempty"` omits `"params"`) |
| `VMIUpsert` | `onVMIUpsert` / `HandleVMIUpsert` | `[v, inOwner, inGen, inIP, inTime, inPhase]` | `v`: `"v1" \| "v2"`<br>`inOwner`: `"u1" \| "u2" \| "unknown"`<br>`inGen`: `1..3`<br>`inIP`: `"ip1" \| "ip2"`<br>`inTime`: `1..2`<br>`inPhase`: `"Running" \| "Failed"` |
| `VMIDelete` | `onVMIDelete` / `HandleVMIDelete` | `[v]` | `v`: `"v1" \| "v2"` |
| `LauncherPodUpsert` | `onLauncherPodUpsert` / `HandlePodUpsert` | `[v, inOwner, inGen, inIP, inTime, inPhase]` | `v`: `"v1" \| "v2"` (parent VMI key)<br>`inOwner`: `"unknown"` (or known `vmiOwner[v]`)<br>`inGen`: `0..3`<br>`inIP`: `"ip1" \| "ip2"`<br>`inTime`: `1..2`<br>`inPhase`: `"Running" \| "Failed"` |
| `LauncherPodDelete` | `onLauncherPodDelete` / `HandlePodDelete` | `[v]` | `v`: `"v1" \| "v2"` (parent VMI key) |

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
| `activeVMI` | `string` | `"none"` | Canonicalized `rt.activeVMIUID` / `rt.activeVMIName` (`""` -> `"none"`) |
| `staleActiveVMIs` | `[]string` | `[]` | Sorted canonical VMI IDs in `rt.staleActiveVMIUIDs` / `rt.staleActiveVMINames` |
| `vmiObserved` | `map[string]bool` | `{"v1":false,"v2":false}` | `_, ok := rt.vmiMetaByKey[v]` |
| `vmiPhase` | `map[string]string` | `{"v1":"Absent","v2":"Absent"}` | `"Absent"`, live `"Running"`, terminal `"Failed"`, or `"Deleted"` after `onVMIDelete` |
| `vmiOwner` | `map[string]string` | `{"v1":"unknown","v2":"unknown"}` | Canonicalized `rt.vmiMetaByKey[v].ownerVMUID` (`""` -> `"unknown"`) |
| `vmiGen` | `map[string]int` | `{"v1":0,"v2":0}` | Canonicalized `rt.vmiMetaByKey[v].vmGen` (`0..3`) |
| `vmiIP` | `map[string]string` | `{"v1":"none","v2":"none"}` | Canonicalized `rt.vmiMetaByKey[v].liveIPs` (`"none"` if empty) |
| `vmiTime` | `map[string]int` | `{"v1":0,"v2":0}` | Normalized `rt.vmiMetaByKey[v].creationTime` rank (`0` = unseen, `1` = base, `2` = later) |
| `vmiSeq` | `map[string]int` | `{"v1":0,"v2":0}` | `rt.vmiSeqByKey[v]` (`0..4`) |
| `everActiveVMI` | `map[string]bool` | `{"v1":false,"v2":false}` | `rt.everActiveVMI[v] \|\| rt.everActiveVMIName[name]` |
| `podPhase` | `map[string]string` | `{"v1":"Absent","v2":"Absent"}` | `"Absent"`, live `"Running"`, terminal `"Failed"`, or `"Deleted"` after `onLauncherPodDelete` |
| `podOwner` | `map[string]string` | `{"v1":"unknown","v2":"unknown"}` | Canonicalized `pod.ownerVMUID` (preserved on last pod meta after terminal/delete; `""` -> `"unknown"`) |
| `podGen` | `map[string]int` | `{"v1":0,"v2":0}` | Canonicalized `pod.vmGen` (`0..3`) |
| `podIP` | `map[string]string` | `{"v1":"none","v2":"none"}` | Canonicalized `pod.liveIPs` (`"none"` if empty) |
| `podTime` | `map[string]int` | `{"v1":0,"v2":0}` | Normalized `pod.creationTime` rank (`0..2`) |
| `podSeq` | `map[string]int` | `{"v1":0,"v2":0}` | `rt.podSeqByKey[podKey]` (`0..4`) |
| `everActivePod` | `map[string]bool` | `{"v1":false,"v2":false}` | `rt.everActivePod[podKey]` |
| `nextSeq` | `int` | `0` | `int(rt.nextSeq)` |
| `pendingFailures` | `[]string` | `[]` | Sorted canonical VMI IDs currently held in `rt.pendingFailures` |
| `emittedDegraded` | `bool` | `false` | Cumulative latch: `true` once `ClusterSyncer` emits `WORKLOAD_STATUS_DEGRADED` with `StatusDetail: "Failed"` |
| `emittedFatalVM` | `bool` | `false` | Cumulative latch: `true` once `onVMUpsert` emits fatal VM status (`ErrImagePull`, `ImagePullBackOff`, `CrashLoopBackOff`, etc.) |

---

## 5. ID, Generation & Timestamp Canonicalizer Rules for Go Trace Recorder

To record real Kubernetes / unit-test objects into bounded constants without hardcoding test names:

1. **VM Owner UIDs (`"u1"`, `"u2"`):** Map non-empty VM UIDs in order of first appearance (`first -> "u1"`, `second -> "u2"`). Map `""` on `rt.vmUID` to `"none"`, and `""` on VMI/Pod `ownerVMUID` to `"unknown"`.
2. **VMI Slots (`"v1"`, `"v2"`):** Key both VMIs and `virt-launcher` pods by parent VMI identity (`vmiUID` if non-empty, else `vmiName`). Map in order of first appearance (`first -> "v1"`, `second -> "v2"`).
3. **IPs (`"ip1"`, `"ip2"`):** Map primary IPv4 strings in order of first appearance (`first -> "ip1"`, `second -> "ip2"`). Map empty IP slice to `"none"`.
4. **Generations (`0..3`):**
   - `rawGen <= 0` -> `0`.
   - If `rawGen > 0` and a higher generation than the recreated/current VM is used (e.g. `rawGen == 12` vs `vmGen == 2`), map `rawGen` to `3` and `2` to `2` (`1` to `1`). In general, map distinct positive generations in the test's scenario onto `{1, 2, 3}` preserving `<`, `==`, `>` order against `rt.vmGeneration`.
5. **Creation Timestamps (`1..2`):** Map the earliest non-zero `creationTimestamp` in the trace (or zero timestamp when tests omit timestamps on an observed VMI/Pod) to `1`, and any timestamp strictly `.After(baseTime)` to `2`. Unobserved slots keep `0`.

---

## 6. Critical Go `ClusterSyncer` Implementation Checklist

Formal model checking with `everystate` uncovered five concrete edge cases that `pkg/k8s` must implement so `ark-control-plane` satisfies all `r3` and `r4` invariants:

### 6.1 `pendingFailures` Map & Re-Evaluation Across All 6 Handlers
Add `pendingFailures map[string]pendingRuntimeFailure` to `vmRuntimeState` in `pkg/k8s/informer_state.go`:

```go
type pendingRuntimeFailure struct {
	vmiKey       string
	vmiName      string
	ownerVMUID   string
	vmGen        int64
	vcpu         uint32
	liveIPs      []string
	creationTime time.Time
	seq          uint64
	everActive   bool
	failDeletion bool
}
```

Re-evaluate `rt.pendingFailures` under `s.mu.Lock()` on **every** callback:
- `onVMUpsert`: Re-evaluate against updated `(vmUID, vmGeneration, desiredIPs, activeVMIUID, staleActiveVMIUIDs)`. Discard if `fa.ownerVMUID != rt.vmUID` or superseded by a confirmed replacement; keep if still deferrable; otherwise flush and emit `WORKLOAD_STATUS_DEGRADED` (`StatusDetail: "Failed"`) after unlocking.
- `onVMDelete`: Clear `rt.pendingFailures` without emitting `DEGRADED`.
- `onVMIUpsert`: Backfill `pod.ownerVMUID` and `pod.vmGen` on matching `rt.launcherPods` **before** evaluating current failure and re-evaluating `rt.pendingFailures`.
- `onVMIDelete`: Re-evaluate `rt.pendingFailures` after deleting `rt.vmis[vmiKey]`.
- `onLauncherPodUpsert`: Evaluate current pod failure (immediate supersede vs defer vs emit) and re-evaluate `rt.pendingFailures` (e.g., if a candidate pod transitions from `Running` to `Failed`, flush the deferred failure!).
- `onLauncherPodDelete`: Re-evaluate `rt.pendingFailures` after deleting `rt.launcherPods[podKey]` (if the sole candidate pod was deleted before its VMI arrived, flush the deferred failure!).

### 6.2 Fix Missing `failEverActive` Sequence Tie-Breaker & Timestamp Order in `isVMIFailureSupersededByLauncherPod`
In `pkg/k8s/informer_launcher_policy.go`, `isVMIFailureSupersededByLauncherPod` currently has three discrepancies compared to `isVMIFailureSupersededByEntry` and `isLauncherPodFailureSupersededByPod`:

1. **Equal-timestamp + same-IP `seq` tie-breaker:** Add `failSeq uint64` and `failEverActive bool` parameters to `isVMIFailureSupersededByLauncherPod`, and add `if failEverActive { return pod.seq > failSeq }` right before the final `return false`. Without this, same-IP + same-second launcher-first replacements (`trace_02` and `TestReviewReplacementLauncherFirstSameIP` with equal timestamps) fall through to `return false`.
2. **Timestamp comparison before `isActiveVMIIdentityTrustworthy`:** Check `if !pod.creationTime.IsZero() && !failTime.IsZero() && !pod.creationTime.Equal(failTime) { return pod.creationTime.After(failTime) }` **before** `if isActiveVMIIdentityTrustworthy(...)` (matching `informer_policy.go` lines 160-163 and `informer_launcher_policy.go` lines 92-95). Otherwise a lagging `rt.activeVMIUID` still pointing to the just-failed old VMI blocks a newer-timestamp replacement launcher pod.
3. **Terminal parent VMI guard:** Record `terminal bool` on `vmiRuntimeMeta` in `rt.vmiMetaByKey`; if `meta, ok := rt.vmiMetaByKey[pod.vmiUID]; ok && meta.terminal`, treat `pod` as ineligible to supersede or defer failures.

### 6.3 Exact Deferral Predicate (`isFailureDeferrableByCandidatePod`)
A failed VMI or launcher pod (`failKey`, `failOwnerVMUID`, `failGen`, ...) is deferred into `rt.pendingFailures[failKey]` (instead of immediately emitting `DEGRADED`) when `!supersededFailure && !rt.vmDeleted && rt.vmUID != "" && failOwnerVMUID == rt.vmUID` and there exists `pod` in `rt.launcherPods` such that:
1. `pod.vmiUID != failKey` (and if `pod.vmiUID == ""` or `failKey == ""`, `pod.vmiName != failName`).
2. `strings.EqualFold(pod.phase, "Running")`.
3. `pod.ownerVMUID == ""`.
4. `_, hasMeta := rt.vmiMetaByKey[pod.vmiUID]; !hasMeta` (and if `pod.vmiUID == ""`, no observed VMI metadata matches `pod.vmiName`).
5. `!rt.staleActiveVMIUIDs[pod.vmiUID]` and `!rt.staleActiveVMINames[pod.vmiName]`.
6. `!(rt.vmGeneration > 0 && pod.vmGen > rt.vmGeneration)` (**`r3` control:** unverified higher-gen pods such as `gen 12 > vmGen 2` must **never** defer or mask current VM failures!).
7. Constructing `hypPod := pod` with `hypPod.ownerVMUID = rt.vmUID` and (if `hypPod.vmGen == 0`) `hypPod.vmGen = rt.vmGeneration` satisfies `isVMIFailureSupersededByLauncherPod(..., failSeq, failEverActive, ..., hypPod)`.

Also tighten `candOwnerUnverifiedAgainstRT` (`pod.ownerVMUID == ""` / `entry.ownerVMUID == ""`) in `isVMIFailureSupersededByEntry`, `isLauncherPodFailureSupersededByPod`, and `isVMIFailureSupersededByLauncherPod` so an unverified-owner entry/pod **never** immediately supersedes a confirmed `failOwnerVMUID == rt.vmUID` failure for **any** `failGen` (unless `isActiveVMIIdentityTrustworthy` designates `cand`); unverified candidate pods always go through deferral until parent VMI ownership is observed.

### 6.4 Three Subtle Re-Evaluation Traps Caught by `everystate`
1. **Never apply cold-historical `!wasEverActive` suppression during `pendingFailures` re-evaluation:** Cold-historical suppression (`failGen < rt.vmGeneration && !wasEverActive`) applies **only** at initial failure observation. Once a live failure is accepted into `pendingFailures` (e.g., at `vmGen = 1`), a subsequent `VMUpsert` bumping `vmGeneration` to `2` without a valid replacement must **flush** `pendingFailures` to `DEGRADED`, not drop it as cold-historical.
2. **Never delete `pendingFailures[vmiKey]` on non-`Failed` pod callbacks:** Only replace/remove `pendingFailures[vmiKey]` when `isFailed` is re-evaluating `vmiKey` itself (or if `onVMIUpsert` observes `vmiKey` itself is non-terminal). A delayed `Pending`/`Running`/`Succeeded` pod event for an already-`Failed` VMI must not erase `pendingFailures[vmiKey]`.
3. **Use earliest active sequence `firstActiveSeq`:** When computing `failSeq` for a runtime whose VMI or pod previously ran (`wasEverActive == true`), use the smaller non-zero sequence number of `(rt.vmiSeqByKey[vmiKey], rt.podSeqByKey[podKey])` so delayed pod arrival on an already-active old VMI cannot invert `cand.seq > failSeq`.

### 6.5 Whitespace Hygiene (`git diff --check`)
Remove the trailing blank line at EOF in `pkg/k8s/informer_runtime_handlers.go` before committing.

---

## 7. Verification Commands

```bash
everystate -workers auto InformerRuntimeOwnership.tla
everystate conform -config InformerRuntimeOwnership.cfg -trace trace_01_same_gen_replacement_launcher_first.ndjson InformerRuntimeOwnership.tla
everystate conform -config InformerRuntimeOwnership.cfg -trace trace_02_deferred_disproved.ndjson InformerRuntimeOwnership.tla
everystate conform -config InformerRuntimeOwnership.cfg -trace trace_03_r3_recreate_unverified_high_gen.ndjson InformerRuntimeOwnership.tla
everystate conform -config InformerRuntimeOwnership.cfg -trace trace_04_r3_launcher_before_vmi_cold_historical.ndjson InformerRuntimeOwnership.tla
everystate conform -config InformerRuntimeOwnership.cfg -trace trace_05_vm_callback_stale_and_fatal.ndjson InformerRuntimeOwnership.tla
```
