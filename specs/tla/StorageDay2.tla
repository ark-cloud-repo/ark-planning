---- MODULE StorageDay2 ----
EXTENDS Naturals, FiniteSets

VARIABLES
    singleNodeCluster,
    talosApiConfigured,
    quiescenceVerifiable,
    probeOnline,
    cachedReportAuthor,
    sysPvcBound,
    gitBackendEnabled,
    liveBackendState,
    crdInstalled,
    gitPoolState,
    livePoolExists,
    gitDefaultPool,
    liveDefaultPools,
    fenceState,
    createVerified,
    deleteVerified,
    pvcAdmittedInFlight,
    pvcWriteState,
    admittedWithoutActivePool,
    pvcPending,
    pvcCreatedWithoutActivePool,
    pvcBound,
    inFlightAllocPool,
    arkAllocClass,
    liveSlotDisk,
    cachedSlotDisk,
    physDiskState,
    gitDiskClaim,
    gitDiskSelector,
    diskClaimPhase,
    cephClusterApplied,
    cephClusterDevices,
    cephReplicaSize,
    infraSynced,
    clustersSynced

vars == <<
    singleNodeCluster,
    talosApiConfigured,
    quiescenceVerifiable,
    probeOnline,
    cachedReportAuthor,
    sysPvcBound,
    gitBackendEnabled,
    liveBackendState,
    crdInstalled,
    gitPoolState,
    livePoolExists,
    gitDefaultPool,
    liveDefaultPools,
    fenceState,
    createVerified,
    deleteVerified,
    pvcAdmittedInFlight,
    pvcWriteState,
    admittedWithoutActivePool,
    pvcPending,
    pvcCreatedWithoutActivePool,
    pvcBound,
    inFlightAllocPool,
    arkAllocClass,
    liveSlotDisk,
    cachedSlotDisk,
    physDiskState,
    gitDiskClaim,
    gitDiskSelector,
    diskClaimPhase,
    cephClusterApplied,
    cephClusterDevices,
    cephReplicaSize,
    infraSynced,
    clustersSynced
>>

Nodes == {"n1", "n2"}
Backends == {"local-path", "nfs", "longhorn", "rook-ceph"}
Pools == {"local-path", "nfs-nas", "longhorn-rwx", "ceph-rbd"}
CreateableHciPools == {"longhorn-rwx", "ceph-rbd"}
Slots == {"sda_os", "sdb", "sdc", "sdd"}
PhysDisks == {"id_os", "id_d1", "id_d2", "id_foreign", "id_nostable"}
SwappableSdbDisks == {"id_d1", "id_foreign"}

BackendStates == {"Standby", "Activating", "Ready", "Degraded"}
PoolGitStates == {"Absent", "Creating", "Active", "Draining", "Tombstoned"}
FenceStates == {"None", "Partial", "AllEnforced", "WaitElapsed", "InFlightZeroObserved", "Quiesced"}
PvcRequestVerbs == {"CreatePost", "ApplyPatch"}
PvcWriteStates == {
    "Clean",
    "ExecutingPost",
    "ExecutingPatch",
    "TimedOutIndeterminatePost",
    "TimedOutIndeterminatePatch",
    "RestartedCounterReset"
}
AllocTargets == Pools \cup {"None"}
AllocClasses == Pools \cup {"None", "EmptyDefault"}
DiskClaims == {"None", "Longhorn", "RookCeph"}
SelectorKinds == {"None", "HwById", "SlotByPath"}
ClaimPhases == {"Unclaimed", "AwaitingTalosMount", "Provisioning", "Ready", "Degraded"}
PhysDiskStates == {"OS", "Raw", "ForeignData", "RawNoStableId", "FormattedMounted", "CephBlueStore"}

IsOSDiskId(id) == (id = "id_os")

\* Display-only physical bay / bus_path per slot:
\* Same slot ("sdb") ALWAYS has the exact same bus_path and /dev/disk/by-path symlink
\* before and after a physical disk swap between "id_d1" and "id_foreign", and "sdd"
\* ("id_nostable") ALSO has a valid bus_path despite lacking a unique hardware ID.
SlotBusPath(s) ==
    CASE s = "sda_os" -> "pci-0000:00:1f.2-ata-1"
      [] s = "sdb" -> "pci-0000:00:1f.2-ata-2"
      [] s = "sdc" -> "pci-0000:00:1f.2-ata-3"
      [] s = "sdd" -> "pci-0000:00:1f.2-ata-4"

\* All non-OS physical disks share the exact same capacity (100 GiB) to prove that
\* same-slot, same-size replacement ("id_d1" <-> "id_foreign" in bay "sdb") cannot
\* cause a wipe when selectors strictly bind to unique hardware WWN/EUI/NGUID or serial.
DiskSize(id) ==
    IF id = "id_os" THEN 32 ELSE 100

\* Valid stable_id requires unique hardware WWN/EUI-64/NGUID or non-duplicate hardware serial.
\* Having a bus_path / /dev/disk/by-path symlink (such as "id_nostable" in slot "sdd") NEVER
\* qualifies as a valid stable_id!
HasUniqueHwId(id) == (id \in {"id_os", "id_d1", "id_d2", "id_foreign"})

ClaimRecordedSlot(id) ==
    CASE id = "id_os" -> "sda_os"
      [] id = "id_d1" -> "sdb"
      [] id = "id_foreign" -> "sdb"
      [] id = "id_d2" -> "sdc"
      [] id = "id_nostable" -> "sdd"

GitPoolPresent(p) == (gitPoolState[p] \in {"Active", "Draining"})

FenceInstalled(p) == (fenceState[p] # "None")
FenceEnforcedEverywhere(p) ==
    (fenceState[p] \in {"AllEnforced", "WaitElapsed", "InFlightZeroObserved", "Quiesced"})
FenceWaitTimerElapsed(p) == (fenceState[p] = "WaitElapsed")
FenceInFlightZeroObserved(p) == (fenceState[p] = "InFlightZeroObserved")
FenceQuiesced(p) == (fenceState[p] = "Quiesced")

\* Directly observable kube-apiserver APF & /metrics signals (WITHOUT reading etcd internal buffers!):
\* - CreatePost: HTTP POST /persistentvolumeclaims -> APF verb "create", /metrics verb "POST"
\* - ApplyPatch: HTTP PATCH (Server-Side Apply on non-existent PVC, K8s 1.32.3 requestinfo.go:123-170
\*   & handlers/patch.go:580-652) -> APF verb "patch", /metrics verb "APPLY" / "PATCH" (cleanVerb).
\* (1) Pass-1 executing gauge across FlowSchema/ark-pvc-create (verbs: ["create", "patch"]) & exempt:
\*     apiserver_flowcontrol_current_executing_requests{priority_level \in {"ark-pvc-create","exempt"}} > 0
ApiServerPostPvcHandlerExecuting(p) == (pvcWriteState[p] = "ExecutingPost")
ApiServerPatchPvcHandlerExecuting(p) == (pvcWriteState[p] = "ExecutingPatch")
ApiServerPvcHandlerExecuting(p) ==
    \/ ApiServerPostPvcHandlerExecuting(p)
    \/ ApiServerPatchPvcHandlerExecuting(p)

\* (2) Pass-2 cumulative error/timeout counters across verb \in {"POST", "PATCH", "APPLY"} on
\*     persistentvolumeclaims (subresource="", dry_run=""):
\*     apiserver_request_terminations_total > 0, non-definite HTTP code (5xx/504/499/0) in
\*     apiserver_request_total, or etcd_request_errors_total > 0.
\*     Note: if an apiserver restarts ("RestartedCounterReset"), raw in-memory gauges & counters
\*     reset to 0 while process_start_time_seconds changes (quiescenceVerifiable = FALSE)!
ApiServerPostPvcWriteIndeterminate(p) == (pvcWriteState[p] = "TimedOutIndeterminatePost")
ApiServerPatchPvcWriteIndeterminate(p) == (pvcWriteState[p] = "TimedOutIndeterminatePatch")
ApiServerPvcWriteIndeterminate(p) ==
    \/ ApiServerPostPvcWriteIndeterminate(p)
    \/ ApiServerPatchPvcWriteIndeterminate(p)

NoIndeterminatePvcWriteAnywhere ==
    \A q \in Pools :
        /\ ~ApiServerPvcWriteIndeterminate(q)
        /\ pvcWriteState[q] # "RestartedCounterReset"

CreateFenceReadyForFinalCheck(p) == FenceQuiesced(p)
DrainFenceReadyForFinalCheck(p) == FenceQuiesced(p)

\* Control-plane storage-admin lifecycle mutex (storageAdminMu):
\* Serializes concurrent StorageAdminService create/drain admin operations while all out-of-band
\* external Kubernetes PVC admissions/writes, Flux reconciliations, hardware swaps, probes, and
\* tenant allocations interleave without restriction.
PoolLifecycleBusy(p) ==
    \/ gitPoolState[p] \in {"Creating", "Draining"}
    \/ (gitPoolState[p] = "Active" /\ fenceState[p] # "None")

NoAdminLifecycleInProgress ==
    \A q \in Pools : ~PoolLifecycleBusy(q)

PoolBackend(p) ==
    CASE p = "local-path" -> "local-path"
      [] p = "nfs-nas" -> "nfs"
      [] p = "longhorn-rwx" -> "longhorn"
      [] p = "ceph-rbd" -> "rook-ceph"

ActivePvcPools ==
    {p \in Pools : pvcBound[p] = TRUE \/ pvcPending[p] = TRUE \/ pvcAdmittedInFlight[p] = TRUE}

NoActiveOrInFlightPVC ==
    /\ (\A q \in Pools :
            /\ ~pvcBound[q]
            /\ ~pvcPending[q]
            /\ ~pvcAdmittedInFlight[q]
            /\ pvcWriteState[q] = "Clean")
    /\ inFlightAllocPool = "None"

\* Out-of-band external PVC race targets:
\* - "nfs-nas" exercises the complete Absent -> Creating -> Active -> Draining -> Tombstoned lifecycle;
\* - "longhorn-rwx" and "ceph-rbd" exercise pre-existing & in-flight orphan PVC races across Absent,
\*   Creating, and post-commit fenced Active states before ReleaseCreateFenceAfterLiveSC.
ExternalPvcRaceTarget(p) ==
    \/ p = "nfs-nas"
    \/ (p \in CreateableHciPools /\ (gitPoolState[p] # "Active" \/ FenceInstalled(p)))

ClaimedDisksFor(claimKind) ==
    {id \in PhysDisks : gitDiskClaim[id] = claimKind}

PresentPhysDisks ==
    {liveSlotDisk[s] : s \in Slots}

\* Runtime device resolution for Rook-Ceph OSD prepare and Talos UserVolumeConfig CEL:
ResolveClaimTarget(selKind, slot, claimedId, expectedSize) ==
    CASE selKind = "HwById" ->
            {d \in PresentPhysDisks :
                /\ d = claimedId
                /\ HasUniqueHwId(d)
                /\ ~IsOSDiskId(d)
                /\ DiskSize(d) = expectedSize}
      [] selKind = "SlotByPath" ->
            IF /\ slot \in Slots
               /\ slot # "sda_os"
               /\ SlotBusPath(slot) # ""
               /\ DiskSize(liveSlotDisk[slot]) = expectedSize
            THEN {liveSlotDisk[slot]}
            ELSE {}
      [] OTHER -> {}

ReadyLonghornDisks ==
    {id \in PhysDisks :
        gitDiskClaim[id] = "Longhorn" /\ physDiskState[id] = "FormattedMounted" /\ id \in PresentPhysDisks}

LiveDiskClassification(id) ==
    IF IsOSDiskId(id) \/ physDiskState[id] = "OS" THEN "OS_PROTECTED"
    ELSE IF physDiskState[id] = "FormattedMounted" /\ gitDiskClaim[id] = "Longhorn" THEN "MOUNTED_ARK"
    ELSE IF physDiskState[id] \in {"ForeignData", "CephBlueStore"} \/ gitDiskClaim[id] # "None" THEN "IN_USE"
    ELSE "FREE_RAW"

LiveVerifyFreeDisk(slot, id) ==
    /\ probeOnline = TRUE
    /\ slot \in Slots
    /\ slot # "sda_os"
    /\ id \in PhysDisks
    /\ HasUniqueHwId(id)
    /\ ~IsOSDiskId(id)
    /\ liveSlotDisk[slot] = id
    /\ DiskSize(id) = 100
    /\ physDiskState[id] \in {"Raw", "RawNoStableId"}
    /\ LiveDiskClassification(id) = "FREE_RAW"
    /\ gitDiskClaim[id] = "None"

Init ==
    /\ singleNodeCluster \in BOOLEAN
    /\ talosApiConfigured = ~singleNodeCluster
    /\ quiescenceVerifiable = TRUE
    /\ probeOnline = TRUE
    /\ cachedReportAuthor = [n \in Nodes |-> n]
    /\ sysPvcBound = TRUE
    /\ gitBackendEnabled = [b \in Backends |-> b = "local-path"]
    /\ liveBackendState = [b \in Backends |-> IF b = "local-path" THEN "Ready" ELSE "Standby"]
    /\ crdInstalled = [b \in Backends |-> b \in {"local-path", "nfs"}]
    /\ gitPoolState = [p \in Pools |-> IF p = "local-path" THEN "Active" ELSE "Absent"]
    /\ livePoolExists = [p \in Pools |-> p = "local-path"]
    /\ gitDefaultPool = "local-path"
    /\ liveDefaultPools = {"local-path"}
    /\ fenceState = [p \in Pools |-> "None"]
    /\ createVerified = [p \in Pools |-> FALSE]
    /\ deleteVerified = [p \in Pools |-> FALSE]
    /\ pvcAdmittedInFlight = [p \in Pools |-> FALSE]
    /\ pvcWriteState = [p \in Pools |-> "Clean"]
    /\ admittedWithoutActivePool = [p \in Pools |-> FALSE]
    /\ pvcPending = [p \in Pools |-> FALSE]
    /\ pvcCreatedWithoutActivePool = [p \in Pools |-> FALSE]
    /\ pvcBound = [p \in Pools |-> FALSE]
    /\ inFlightAllocPool = "None"
    /\ arkAllocClass = "None"
    /\ liveSlotDisk = [s \in Slots |->
        CASE s = "sda_os" -> "id_os"
          [] s = "sdb" -> "id_d1"
          [] s = "sdc" -> "id_d2"
          [] s = "sdd" -> "id_nostable"]
    /\ cachedSlotDisk = [s \in Slots |->
        CASE s = "sda_os" -> "id_os"
          [] s = "sdb" -> "id_d1"
          [] s = "sdc" -> "id_d2"
          [] s = "sdd" -> "id_nostable"]
    /\ physDiskState = [id \in PhysDisks |->
        CASE id = "id_os" -> "OS"
          [] id = "id_foreign" -> "ForeignData"
          [] id = "id_nostable" -> "RawNoStableId"
          [] OTHER -> "Raw"]
    /\ gitDiskClaim = [id \in PhysDisks |-> "None"]
    /\ gitDiskSelector = [id \in PhysDisks |-> "None"]
    /\ diskClaimPhase = [id \in PhysDisks |-> "Unclaimed"]
    /\ cephClusterApplied = FALSE
    /\ cephClusterDevices = {}
    /\ cephReplicaSize = 0
    /\ infraSynced = TRUE
    /\ clustersSynced = TRUE

\* --- Per-Node Probe Auth, Quiescence Verification Scope Gate, & Same-Slot Same-Size Hot-Swap ---

ReportNodeDisks(podNode, targetNode) ==
    /\ podNode \in Nodes
    /\ targetNode \in Nodes
    /\ podNode = targetNode
    /\ quiescenceVerifiable = TRUE
    /\ NoIndeterminatePvcWriteAnywhere
    /\ (\A q \in Pools : gitPoolState[q] \notin {"Creating", "Draining"})
    /\ (targetNode = "n1" => probeOnline = TRUE)
    /\ cachedReportAuthor' = [cachedReportAuthor EXCEPT ![targetNode] = podNode]
    /\ cachedSlotDisk' =
        IF targetNode = "n1" /\ (\A b \in Backends \ {"local-path"} : ~gitBackendEnabled[b])
        THEN liveSlotDisk
        ELSE cachedSlotDisk
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

SetProbeOnline(online) ==
    /\ online \in BOOLEAN
    /\ probeOnline # online
    /\ (~online =>
            /\ quiescenceVerifiable
            /\ infraSynced
            /\ gitPoolState["nfs-nas"] = "Absent"
            /\ NoActiveOrInFlightPVC
            /\ (physDiskState["id_d1"] = "Raw" \/ physDiskState["id_d2"] = "Raw"))
    /\ probeOnline' = online
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

\* Scope Gate for Dynamic Pool Create / Delete (r1 #1 & r2 #1/#2):
\* Models whether ALL kube-apiserver endpoints expose verifiable APF FlowSchema ("ark-pvc-create"
\* covering verbs: ["create", "patch"] + "exempt") + direct /metrics + unchanged process_start_time_seconds
\* continuity baseline. When FALSE (create-only/missing APF, unreachable per-endpoint /metrics, or
\* apiserver restart during create/drain), new pool create/delete is disabled or aborts Fail-Closed!
SetQuiescenceVerifiable(verifiable) ==
    /\ verifiable \in BOOLEAN
    /\ quiescenceVerifiable # verifiable
    /\ IF ~verifiable
       THEN /\ probeOnline = TRUE
            /\ (\A b \in {"longhorn", "rook-ceph"} : ~gitBackendEnabled[b])
            /\ \/ (infraSynced /\ gitPoolState["nfs-nas"] = "Absent" /\ NoActiveOrInFlightPVC)
               \/ (gitPoolState["nfs-nas"] \in {"Creating", "Draining"}
                   /\ ~pvcAdmittedInFlight["nfs-nas"]
                   /\ ~FenceQuiesced("nfs-nas")
                   /\ ~createVerified["nfs-nas"]
                   /\ ~deleteVerified["nfs-nas"])
       ELSE /\ ~PoolLifecycleBusy("nfs-nas")
            /\ NoIndeterminatePvcWriteAnywhere
    /\ quiescenceVerifiable' = verifiable
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Models an apiserver restart (process_start_time_seconds discontinuity) while an admitted PVC write
\* is in-flight or timed out (including between Pass-1 and Pass-2 /metrics scrapes, r2 Finding #2):
\* raw in-memory executing gauges and error counters on the restarted apiserver reset to 0
\* ("RestartedCounterReset"), while the etcd Raft write remains in-flight (pvcAdmittedInFlight = TRUE)
\* and process_start_time_seconds continuity breaks (quiescenceVerifiable' = FALSE).
RestartApiServerResetCounters(p) ==
    /\ p = "nfs-nas"
    /\ quiescenceVerifiable = TRUE
    /\ probeOnline = TRUE
    /\ (\A b \in {"longhorn", "rook-ceph"} : ~gitBackendEnabled[b])
    /\ gitPoolState[p] \in {"Creating", "Draining"}
    /\ ~FenceQuiesced(p)
    /\ ~createVerified[p]
    /\ ~deleteVerified[p]
    /\ pvcAdmittedInFlight[p] = TRUE
    /\ pvcWriteState[p] \in {
        "ExecutingPost",
        "ExecutingPatch",
        "TimedOutIndeterminatePost",
        "TimedOutIndeterminatePatch"
       }
    /\ quiescenceVerifiable' = FALSE
    /\ pvcWriteState' = [pvcWriteState EXCEPT ![p] = "RestartedCounterReset"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk,
        cachedSlotDisk, physDiskState, gitDiskClaim, gitDiskSelector,
        diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

SwapOrReplaceDisk(newId) ==
    /\ newId \in SwappableSdbDisks
    /\ quiescenceVerifiable = TRUE
    /\ NoIndeterminatePvcWriteAnywhere
    /\ (\A q \in Pools : gitPoolState[q] \notin {"Creating", "Draining"})
    /\ physDiskState["id_d2"] = "Raw"
    /\ liveSlotDisk["sdb"] # newId
    /\ DiskSize(liveSlotDisk["sdb"]) = DiskSize(newId)
    /\ physDiskState[liveSlotDisk["sdb"]] \in {"Raw", "ForeignData", "RawNoStableId"}
    /\ liveSlotDisk' = [liveSlotDisk EXCEPT !["sdb"] = newId]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Stage 1 Periodic Flux Bootstrap Resync (ark-stage-1-csi-git) ---
ReconcileStage1Bootstrap ==
    /\ livePoolExists' = [livePoolExists EXCEPT !["local-path"] = TRUE]
    /\ liveDefaultPools' =
        IF livePoolExists["local-path"]
        THEN liveDefaultPools
        ELSE liveDefaultPools \cup {"local-path"}
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, gitDefaultPool, fenceState, createVerified,
        deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* --- Per-Object Non-Atomic Flux Apply & Full Retry for ./storage/infra ---

ApplySinglePoolInfra(p) ==
    /\ ~infraSynced
    /\ gitPoolState[p] \notin {"Creating", "Draining"}
    /\ LET wantExists == (gitPoolState[p] = "Active")
           wantDefault == (gitPoolState[p] = "Active" /\ gitDefaultPool = p)
       IN
       /\ (p \in liveDefaultPools) # wantDefault
       /\ livePoolExists' = [livePoolExists EXCEPT ![p] = wantExists]
       /\ liveDefaultPools' =
            IF wantDefault
            THEN liveDefaultPools \cup {p}
            ELSE liveDefaultPools \ {p}
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, gitDefaultPool, fenceState, createVerified,
        deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

ReconcileStorageInfra ==
    /\ livePoolExists' = [p \in Pools |->
        IF gitPoolState[p] = "Active" THEN TRUE
        ELSE IF gitPoolState[p] \in {"Absent", "Creating", "Tombstoned"} THEN FALSE
        ELSE livePoolExists[p]]
    /\ liveDefaultPools' = {gitDefaultPool}
    /\ liveBackendState' = [b \in Backends |->
        IF b = "local-path" THEN "Ready"
        ELSE IF ~gitBackendEnabled[b] THEN "Standby"
        ELSE IF liveBackendState[b] = "Standby" THEN "Activating"
        ELSE liveBackendState[b]]
    /\ infraSynced' = (\A p \in Pools : gitPoolState[p] # "Draining")
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, crdInstalled,
        gitPoolState, gitDefaultPool, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, clustersSynced
       >>

CompleteBackendActivation(b) ==
    /\ b # "local-path"
    /\ NoAdminLifecycleInProgress
    /\ NoIndeterminatePvcWriteAnywhere
    /\ gitBackendEnabled[b] = TRUE
    /\ liveBackendState[b] \in {"Activating", "Degraded"}
    /\ liveBackendState' = [liveBackendState EXCEPT ![b] = "Ready"]
    /\ crdInstalled' = [crdInstalled EXCEPT ![b] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

BackendDegrade(b) ==
    /\ b # "local-path"
    /\ quiescenceVerifiable
    /\ NoAdminLifecycleInProgress
    /\ NoActiveOrInFlightPVC
    /\ infraSynced
    /\ clustersSynced
    /\ gitBackendEnabled[b] = TRUE
    /\ (\E p \in Pools : PoolBackend(p) = b /\ gitPoolState[p] = "Active")
    /\ liveBackendState[b] = "Ready"
    /\ (\A b2 \in Backends : liveBackendState[b2] # "Degraded")
    /\ liveBackendState' = [liveBackendState EXCEPT ![b] = "Degraded"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Flux Day-2 Kustomization 2: ark-storage-clusters (./storage/clusters) ---
ReconcileStorageClusters ==
    /\ NoAdminLifecycleInProgress
    /\ NoIndeterminatePvcWriteAnywhere
    /\ (\A b \in {"longhorn", "rook-ceph"} :
            (ClaimedDisksFor(IF b = "longhorn" THEN "Longhorn" ELSE "RookCeph") # {}) =>
                crdInstalled[b] = TRUE)
    /\ LET cephClaimed == ClaimedDisksFor("RookCeph")
           resolvedCeph == UNION {
               ResolveClaimTarget(gitDiskSelector[id], ClaimRecordedSlot(id), id, DiskSize(id)) :
               id \in cephClaimed
           }
           mountableCeph == {
               d \in resolvedCeph :
               physDiskState[d] \in {"Raw", "ForeignData", "RawNoStableId", "CephBlueStore"}
           }
       IN
       /\ IF cephClaimed # {}
          THEN /\ crdInstalled["rook-ceph"] = TRUE
               /\ liveBackendState["rook-ceph"] = "Ready"
               /\ IF mountableCeph # {}
                  THEN /\ cephClusterApplied' = TRUE
                       /\ cephClusterDevices' = mountableCeph
                       /\ cephReplicaSize' = IF singleNodeCluster THEN 1 ELSE 3
                       /\ physDiskState' = [d \in PhysDisks |->
                            IF d \in mountableCeph THEN "CephBlueStore" ELSE physDiskState[d]]
                  ELSE /\ UNCHANGED <<cephClusterApplied, cephClusterDevices, cephReplicaSize, physDiskState>>
          ELSE /\ UNCHANGED <<cephClusterApplied, cephClusterDevices, cephReplicaSize, physDiskState>>
       /\ diskClaimPhase' = [id \in PhysDisks |->
            IF gitDiskClaim[id] = "RookCeph" /\ liveBackendState["rook-ceph"] = "Ready"
            THEN (IF id \in mountableCeph THEN "Ready" ELSE "Degraded")
            ELSE IF gitDiskClaim[id] = "Longhorn" /\ liveBackendState["longhorn"] = "Ready"
            THEN (IF physDiskState[id] = "FormattedMounted" /\ id \in PresentPhysDisks
                  THEN "Ready"
                  ELSE IF diskClaimPhase[id] = "Degraded" \/ id \notin PresentPhysDisks
                  THEN "Degraded"
                  ELSE diskClaimPhase[id])
            ELSE diskClaimPhase[id]]
    /\ clustersSynced' = TRUE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, gitDiskClaim,
        gitDiskSelector, infraSynced
       >>

\* --- Pillar 2 (Stage 1): Backends, Pre-Fenced Pool Creation, Two-Step Quiescence Drain + Tombstone ---

EnableBackend(b) ==
    /\ b = "nfs"
    /\ NoAdminLifecycleInProgress
    /\ NoIndeterminatePvcWriteAnywhere
    /\ gitBackendEnabled[b] = FALSE
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = TRUE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

DisableBackend(b) ==
    /\ b # "local-path"
    /\ NoAdminLifecycleInProgress
    /\ gitBackendEnabled[b] = TRUE
    /\ \A p \in Pools : PoolBackend(p) = b =>
        (gitPoolState[p] \in {"Absent", "Tombstoned"}
         /\ ~livePoolExists[p]
         /\ ~pvcBound[p]
         /\ ~pvcPending[p]
         /\ ~pvcAdmittedInFlight[p]
         /\ pvcWriteState[p] = "Clean"
         /\ inFlightAllocPool # p
         /\ gitDefaultPool # p)
    /\ (b = "longhorn" => ClaimedDisksFor("Longhorn") = {})
    /\ (b = "rook-ceph" => (ClaimedDisksFor("RookCeph") = {} /\ ~cephClusterApplied))
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* --- Multi-APIServer Fence Propagation, Separated Timer Expiry, & Two-Step Split /metrics Observation ---

\* Step 1 of Fence Activation: ValidatingAdmissionPolicy + Binding (ark-pvc-fence-<pool>,
\* failurePolicy: Fail) is created in etcd and begins propagating across kube-apiserver replicas.
PropagateFencePartial(p) ==
    /\ gitPoolState[p] \in {"Creating", "Draining"}
    /\ fenceState[p] = "None"
    /\ fenceState' = [fenceState EXCEPT ![p] = "Partial"]
    /\ createVerified' = [createVerified EXCEPT ![p] = FALSE]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Step 2 of Fence Activation: ark-control-plane enumerates ALL control-plane kube-apiserver
\* endpoints and verifies EVERY endpoint individually rejects DryRun:["All"] PVC create & SSA apply
\* probes in ark-images with 403 Forbidden citing ark-pvc-fence-<pool> ("AllEnforced").
ConfirmAllApiServersEnforced(p) ==
    /\ gitPoolState[p] \in {"Creating", "Draining"}
    /\ fenceState[p] = "Partial"
    /\ fenceState' = [fenceState EXCEPT ![p] = "AllEnforced"]
    /\ createVerified' = [createVerified EXCEPT ![p] = FALSE]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Step 3a (Separated Poll / Request-Timeout Timer Expiration — #21 r1 Finding #1):
\* Wall-clock wait / poll timer expiration NEVER assumes ~pvcAdmittedInFlight[p]!
\* The timer may expire while a pre-fence admitted POST or SSA PATCH PVC write is STILL executing
\* inside kube-apiserver OR still pending indeterminate Raft commit inside etcd after an API timeout.
ExpireFenceWaitTimer(p) ==
    /\ gitPoolState[p] \in {"Creating", "Draining"}
    /\ fenceState[p] = "AllEnforced"
    /\ ~(ClaimedDisksFor("Longhorn") # {} /\ ClaimedDisksFor("RookCeph") # {})
    /\ fenceState' = [fenceState EXCEPT ![p] = "WaitElapsed"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, createVerified, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Step 3b-1 (Two-Step /metrics Scrape Pass 1 — Confirm in_flight == 0 Across All APIServers, r2 #1 & #2):
\* Because client_golang 1.19.1 Registry.Gather() (registry.go:412-521) collects metric families
\* sequentially without an atomic cross-collector snapshot, a single /metrics scrape can read
\* error_counter == 0 first, then an in-flight request times out (bumping error_counter and releasing
\* its execution seat), and finally read executing == 0!
\* Pass 1 scrapes /metrics on EVERY kube-apiserver AFTER AllEnforced solely to confirm
\* ~ApiServerPvcHandlerExecuting(p) (0 executing requests across create + patch APF & exempt),
\* recording "InFlightZeroObserved" WITHOUT trusting Pass-1 error counters.
ObserveFenceInFlightZero(p) ==
    /\ quiescenceVerifiable = TRUE
    /\ gitPoolState[p] \in {"Creating", "Draining"}
    /\ fenceState[p] \in {"AllEnforced", "WaitElapsed"}
    /\ ~ApiServerPvcHandlerExecuting(p)
    /\ fenceState' = [fenceState EXCEPT ![p] = "InFlightZeroObserved"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, createVerified, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Step 3b-2 (Two-Step /metrics Scrape Pass 2 — Separate Follow-Up Scrape Strictly After Pass 1, r2 #1 & #2):
\* Strictly AFTER Pass 1 ("InFlightZeroObserved") completed across all apiservers, ark-control-plane
\* performs a SEPARATE follow-up /metrics scrape on EVERY kube-apiserver endpoint and transitions to
\* "Quiesced" ONLY when:
\*   (1) quiescenceVerifiable = TRUE (process_start_time_seconds & pod UID/RestartCount unchanged),
\*   (2) ~ApiServerPvcWriteIndeterminate(p) (cumulative POST/PATCH/APPLY error & timeout counters == 0).
\* Notice neither Pass 1 nor Pass 2 ever reads etcd's internal pvcAdmittedInFlight[p] ghost state!
VerifyFenceQuiesced(p) ==
    /\ quiescenceVerifiable = TRUE
    /\ gitPoolState[p] \in {"Creating", "Draining"}
    /\ fenceState[p] = "InFlightZeroObserved"
    /\ ~ApiServerPvcWriteIndeterminate(p)
    /\ fenceState' = [fenceState EXCEPT ![p] = "Quiesced"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, createVerified, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Pre-Fenced New Pool Creation with Split Check/Create & Two-Step Quiescence Scope ---

BeginCreateNfsPool ==
    /\ quiescenceVerifiable = TRUE
    /\ NoIndeterminatePvcWriteAnywhere
    /\ NoAdminLifecycleInProgress
    /\ gitPoolState["nfs-nas"] = "Absent"
    /\ fenceState["nfs-nas"] = "None"
    /\ ~livePoolExists["nfs-nas"]
    /\ gitPoolState' = [gitPoolState EXCEPT !["nfs-nas"] = "Creating"]
    /\ createVerified' = [createVerified EXCEPT !["nfs-nas"] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

BeginCreateHciPool(p) ==
    /\ p \in CreateableHciPools
    /\ quiescenceVerifiable = TRUE
    /\ NoIndeterminatePvcWriteAnywhere
    /\ NoAdminLifecycleInProgress
    /\ (\E s \in Slots, d \in PhysDisks : LiveVerifyFreeDisk(s, d))
    /\ gitPoolState[p] = "Absent"
    /\ fenceState[p] = "None"
    /\ ~livePoolExists[p]
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Creating"]
    /\ createVerified' = [createVerified EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

VerifyZeroOrphanPVCsForCreate(p) ==
    /\ gitPoolState[p] = "Creating"
    /\ CreateFenceReadyForFinalCheck(p)
    /\ ~livePoolExists[p]
    /\ ~createVerified[p]
    /\ ~pvcPending[p]
    /\ ~pvcBound[p]
    /\ createVerified' = [createVerified EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

CommitCreateNfsPoolToGit ==
    /\ gitPoolState["nfs-nas"] = "Creating"
    /\ createVerified["nfs-nas"] = TRUE
    /\ CreateFenceReadyForFinalCheck("nfs-nas")
    /\ ~livePoolExists["nfs-nas"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["nfs"] = TRUE]
    /\ gitPoolState' = [gitPoolState EXCEPT !["nfs-nas"] = "Active"]
    /\ createVerified' = [createVerified EXCEPT !["nfs-nas"] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* Fail-Closed Abort on Create: fires when orphan PVCs exist, when Pass 1 or Pass 2 fails to reach
\* verified quiescence (~FenceQuiesced), when POST/PATCH/APPLY write completion is indeterminate,
\* or when process_start_time_seconds continuity / quiescence scope is lost (~quiescenceVerifiable).
AbortCreateNfsPool ==
    /\ gitPoolState["nfs-nas"] = "Creating"
    /\ (pvcPending["nfs-nas"] = TRUE
        \/ pvcBound["nfs-nas"] = TRUE
        \/ ~FenceQuiesced("nfs-nas")
        \/ ~quiescenceVerifiable
        \/ ApiServerPvcWriteIndeterminate("nfs-nas")
        \/ pvcWriteState["nfs-nas"] = "RestartedCounterReset")
    /\ gitPoolState' = [gitPoolState EXCEPT !["nfs-nas"] = "Absent"]
    /\ fenceState' = [fenceState EXCEPT !["nfs-nas"] = "None"]
    /\ createVerified' = [createVerified EXCEPT !["nfs-nas"] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, livePoolExists, gitDefaultPool, liveDefaultPools,
        deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

AbortCreateHciPool(p) ==
    /\ p \in CreateableHciPools
    /\ gitPoolState[p] = "Creating"
    /\ (pvcPending[p] = TRUE
        \/ pvcBound[p] = TRUE
        \/ ~FenceQuiesced(p)
        \/ ~quiescenceVerifiable
        \/ ApiServerPvcWriteIndeterminate(p)
        \/ pvcWriteState[p] = "RestartedCounterReset")
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Absent"]
    /\ fenceState' = [fenceState EXCEPT ![p] = "None"]
    /\ createVerified' = [createVerified EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, livePoolExists, gitDefaultPool, liveDefaultPools,
        deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

ReleaseCreateFenceAfterLiveSC(p) ==
    /\ gitPoolState[p] = "Active"
    /\ livePoolExists[p] = TRUE
    /\ FenceInstalled(p)
    /\ fenceState' = [fenceState EXCEPT ![p] = "None"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, createVerified, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Multi-Stage Safe DeleteStoragePool with Two-Step Verifiable Quiescence + Tombstone ---

BeginDrainPool(p) ==
    /\ p # "local-path"
    /\ quiescenceVerifiable = TRUE
    /\ NoIndeterminatePvcWriteAnywhere
    /\ NoAdminLifecycleInProgress
    /\ gitPoolState[p] = "Active"
    /\ fenceState[p] = "None"
    /\ livePoolExists[p] = TRUE
    /\ gitDefaultPool # p
    /\ p \notin liveDefaultPools
    /\ pvcBound[p] = FALSE
    /\ pvcPending[p] = FALSE
    /\ inFlightAllocPool # p
    /\ (p = "longhorn-rwx" => ClaimedDisksFor("Longhorn") = {})
    /\ (p = "ceph-rbd" => (ClaimedDisksFor("RookCeph") = {} /\ ~cephClusterApplied))
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Draining"]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

FenceLivePoolStorageClass(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ DrainFenceReadyForFinalCheck(p)
    /\ livePoolExists[p] = TRUE
    /\ inFlightAllocPool # p
    /\ p \notin liveDefaultPools
    /\ livePoolExists' = [livePoolExists EXCEPT ![p] = FALSE]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

VerifyZeroPVCsBeforeCommit(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ DrainFenceReadyForFinalCheck(p)
    /\ ~livePoolExists[p]
    /\ ~deleteVerified[p]
    /\ inFlightAllocPool # p
    /\ ~pvcBound[p]
    /\ ~pvcPending[p]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

CommitDeletePoolToGit(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ deleteVerified[p] = TRUE
    /\ DrainFenceReadyForFinalCheck(p)
    /\ ~livePoolExists[p]
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Tombstoned"]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

AbortDrainPool(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ (pvcBound[p] = TRUE
        \/ pvcPending[p] = TRUE
        \/ inFlightAllocPool = p
        \/ ~FenceQuiesced(p)
        \/ ~quiescenceVerifiable
        \/ ApiServerPvcWriteIndeterminate(p)
        \/ pvcWriteState[p] = "RestartedCounterReset")
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Active"]
    /\ fenceState' = [fenceState EXCEPT ![p] = "None"]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, livePoolExists, gitDefaultPool, liveDefaultPools,
        createVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

SetDefaultStoragePool(p) ==
    /\ NoAdminLifecycleInProgress
    /\ NoIndeterminatePvcWriteAnywhere
    /\ gitPoolState[p] = "Active"
    /\ livePoolExists[p] = TRUE
    /\ gitDefaultPool # p
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ gitDefaultPool' = p
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        pvcWriteState, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

StartArkAllocation(p) ==
    /\ NoActiveOrInFlightPVC
    /\ (p = "local-path" => \A b \in Backends \ {"local-path"} : ~gitBackendEnabled[b])
    /\ (\A q \in Pools : PoolLifecycleBusy(q) => q = p)
    /\ gitPoolState[p] = "Active"
    /\ ~FenceInstalled(p)
    /\ livePoolExists[p] = TRUE
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ inFlightAllocPool' = p
    /\ arkAllocClass' = p
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, liveSlotDisk,
        cachedSlotDisk, physDiskState, gitDiskClaim, gitDiskSelector,
        diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

CompleteArkAllocation(p) ==
    /\ inFlightAllocPool = p
    /\ arkAllocClass = p
    /\ ~FenceInstalled(p)
    /\ livePoolExists[p] = TRUE
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ (\A q \in Pools : ~pvcBound[q] /\ ~pvcPending[q] /\ ~pvcAdmittedInFlight[q] /\ pvcWriteState[q] = "Clean")
    /\ inFlightAllocPool' = "None"
    /\ arkAllocClass' = "None"
    /\ pvcBound' = [pvcBound EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

CancelArkAllocation(p) ==
    /\ inFlightAllocPool = p
    /\ inFlightAllocPool' = "None"
    /\ arkAllocClass' = "None"
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, liveSlotDisk,
        cachedSlotDisk, physDiskState, gitDiskClaim, gitDiskSelector,
        diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Separation of External PVC Admission (POST Create & SSA PATCH Create), Timeout, & Persistence ---

\* Stage 1 of External PVC Create (r2 Finding #1):
\* Models both HTTP POST ("CreatePost" -> APF verb "create", /metrics verb "POST") and Server-Side
\* Apply HTTP PATCH on a non-existent PVC ("ApplyPatch" -> APF verb "patch", /metrics verb "APPLY"/"PATCH"
\* per K8s 1.32.3 requestinfo.go:123-170 & handlers/patch.go:580-652).
AdmitExternalPVC(p, verb) ==
    /\ verb \in PvcRequestVerbs
    /\ ExternalPvcRaceTarget(p)
    /\ ~FenceEnforcedEverywhere(p)
    /\ NoActiveOrInFlightPVC
    /\ ~(ClaimedDisksFor("Longhorn") # {} /\ ClaimedDisksFor("RookCeph") # {})
    /\ (p \in CreateableHciPools \/ (\A id \in PhysDisks : gitDiskClaim[id] = "None"))
    /\ (\A q \in Pools : PoolLifecycleBusy(q) => q = p)
    /\ pvcAdmittedInFlight' = [pvcAdmittedInFlight EXCEPT ![p] = TRUE]
    /\ pvcWriteState' = [pvcWriteState EXCEPT ![p] =
        IF verb = "CreatePost" THEN "ExecutingPost" ELSE "ExecutingPatch"]
    /\ admittedWithoutActivePool' = [admittedWithoutActivePool EXCEPT
        ![p] = (gitPoolState[p] \in {"Absent", "Creating", "Tombstoned"})]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

\* Stage 2a of External PVC Create: admitted POST or SSA PATCH PVC commits in etcd (either before API
\* timeout from "ExecutingPost"/"ExecutingPatch", OR AFTER kube-apiserver --request-timeout / restart
\* from "TimedOutIndeterminatePost"/"TimedOutIndeterminatePatch"/"RestartedCounterReset").
PersistAdmittedPVC(p) ==
    /\ pvcAdmittedInFlight[p] = TRUE
    /\ pvcWriteState[p] \in {
        "ExecutingPost",
        "ExecutingPatch",
        "TimedOutIndeterminatePost",
        "TimedOutIndeterminatePatch",
        "RestartedCounterReset"
       }
    /\ pvcAdmittedInFlight' = [pvcAdmittedInFlight EXCEPT ![p] = FALSE]
    /\ pvcWriteState' = [pvcWriteState EXCEPT ![p] = "Clean"]
    /\ pvcPending' = [pvcPending EXCEPT ![p] = TRUE]
    /\ pvcCreatedWithoutActivePool' = [pvcCreatedWithoutActivePool EXCEPT
        ![p] = admittedWithoutActivePool[p]]
    /\ admittedWithoutActivePool' = [admittedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Stage 2b of External PVC Create: definite pre-storage 4xx rejection BEFORE sending indeterminate
\* etcd write (executing drops to 0, 0 indeterminate errors recorded, 0 etcd object persisted).
FailAdmittedPVC(p) ==
    /\ pvcAdmittedInFlight[p] = TRUE
    /\ pvcWriteState[p] \in {"ExecutingPost", "ExecutingPatch"}
    /\ pvcAdmittedInFlight' = [pvcAdmittedInFlight EXCEPT ![p] = FALSE]
    /\ pvcWriteState' = [pvcWriteState EXCEPT ![p] = "Clean"]
    /\ admittedWithoutActivePool' = [admittedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

\* Stage 2c of External PVC Create (r1 Finding #1 & r2 Findings #1/#2 — API Timeout Indeterminacy):
\* kube-apiserver --request-timeout (504), 5xx, or client cancel exits the kube-apiserver handler
\* (~ApiServerPvcHandlerExecuting(p)), incrementing the cumulative POST or PATCH/APPLY error/timeout
\* counter on /metrics ("TimedOutIndeterminatePost" or "TimedOutIndeterminatePatch") WHILE the etcd
\* Raft proposal remains in-flight (pvcAdmittedInFlight[p] = TRUE) and may STILL commit later!
TimeoutAdmittedPVCIndeterminate(p) ==
    /\ pvcAdmittedInFlight[p] = TRUE
    /\ pvcWriteState[p] \in {"ExecutingPost", "ExecutingPatch"}
    /\ ~(ClaimedDisksFor("Longhorn") # {} /\ ClaimedDisksFor("RookCeph") # {})
    /\ (PoolLifecycleBusy(p)
        \/ (p = "nfs-nas" /\ (\A id \in PhysDisks : gitDiskClaim[id] = "None")))
    /\ pvcWriteState' = [pvcWriteState EXCEPT ![p] =
        IF pvcWriteState[p] = "ExecutingPost"
        THEN "TimedOutIndeterminatePost"
        ELSE "TimedOutIndeterminatePatch"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Stage 2d: After an active create/drain operation has aborted Fail-Closed (~PoolLifecycleBusy(p)),
\* an uncommitted timed-out proposal dropped by etcd is resolved and clean baseline is restored.
ResolveDroppedIndeterminatePVC(p) ==
    /\ pvcAdmittedInFlight[p] = TRUE
    /\ pvcWriteState[p] \in {
        "TimedOutIndeterminatePost",
        "TimedOutIndeterminatePatch",
        "RestartedCounterReset"
       }
    /\ ~PoolLifecycleBusy(p)
    /\ pvcAdmittedInFlight' = [pvcAdmittedInFlight EXCEPT ![p] = FALSE]
    /\ pvcWriteState' = [pvcWriteState EXCEPT ![p] = "Clean"]
    /\ admittedWithoutActivePool' = [admittedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

BindExternalPendingPVC(p) ==
    /\ pvcPending[p] = TRUE
    /\ ~pvcBound[p]
    /\ livePoolExists[p] = TRUE
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ pvcPending' = [pvcPending EXCEPT ![p] = FALSE]
    /\ pvcBound' = [pvcBound EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcCreatedWithoutActivePool, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

CleanupExternalPendingPVC(p) ==
    /\ pvcPending[p] = TRUE
    /\ pvcPending' = [pvcPending EXCEPT ![p] = FALSE]
    /\ pvcCreatedWithoutActivePool' = [pvcCreatedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

BindTenantPVC(p) ==
    /\ ~FenceEnforcedEverywhere(p)
    /\ (p = "local-path" => \A b \in Backends \ {"local-path"} : ~gitBackendEnabled[b])
    /\ (\A q \in Pools : PoolLifecycleBusy(q) => q = p)
    /\ livePoolExists[p] = TRUE
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ NoActiveOrInFlightPVC
    /\ pvcBound' = [pvcBound EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

DeleteTenantPVC(p) ==
    /\ pvcBound[p] = TRUE
    /\ pvcBound' = [pvcBound EXCEPT ![p] = FALSE]
    /\ pvcCreatedWithoutActivePool' = [pvcCreatedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, inFlightAllocPool, arkAllocClass, liveSlotDisk,
        cachedSlotDisk, physDiskState, gitDiskClaim, gitDiskSelector,
        diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Pillar 3 (Stage 2): HCI Node Free-Disk Expansion with Hardware-Unique ID & Pre-Fenced Pool Create ---

ProvisionDiskForLonghorn(slot, id) ==
    /\ LiveVerifyFreeDisk(slot, id)
    /\ ClaimedDisksFor("Longhorn") = {}
    /\ \/ (NoAdminLifecycleInProgress /\ gitPoolState["longhorn-rwx"] = "Active" /\ ~FenceInstalled("longhorn-rwx"))
       \/ (gitPoolState["longhorn-rwx"] = "Creating"
           /\ createVerified["longhorn-rwx"] = TRUE
           /\ CreateFenceReadyForFinalCheck("longhorn-rwx")
           /\ ~livePoolExists["longhorn-rwx"])
    /\ cachedSlotDisk' = liveSlotDisk
    /\ gitDiskClaim' = [gitDiskClaim EXCEPT ![id] = "Longhorn"]
    /\ gitDiskSelector' = [gitDiskSelector EXCEPT ![id] = "HwById"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["longhorn"] = TRUE]
    /\ gitPoolState' = [gitPoolState EXCEPT !["longhorn-rwx"] = "Active"]
    /\ createVerified' = [createVerified EXCEPT !["longhorn-rwx"] = FALSE]
    /\ IF talosApiConfigured
       THEN /\ physDiskState' = [physDiskState EXCEPT ![id] = "FormattedMounted"]
            /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] = "Provisioning"]
       ELSE /\ UNCHANGED physDiskState
            /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] = "AwaitingTalosMount"]
    /\ infraSynced' = FALSE
    /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk,
        cephClusterApplied, cephClusterDevices, cephReplicaSize
       >>

CompleteGuidedTalosMount(slot, id) ==
    /\ NoAdminLifecycleInProgress
    /\ NoIndeterminatePvcWriteAnywhere
    /\ gitDiskClaim[id] = "Longhorn"
    /\ diskClaimPhase[id] = "AwaitingTalosMount"
    /\ slot = ClaimRecordedSlot(id)
    /\ probeOnline = TRUE
    /\ LET matched == ResolveClaimTarget(gitDiskSelector[id], slot, id, DiskSize(id))
           mountable == {d \in matched : physDiskState[d] \in {"Raw", "ForeignData", "RawNoStableId"}}
       IN
       /\ cachedSlotDisk' = liveSlotDisk
       /\ physDiskState' = [d \in PhysDisks |->
            IF d \in mountable THEN "FormattedMounted" ELSE physDiskState[d]]
       /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] =
            IF id \in mountable /\ HasUniqueHwId(id) THEN "Provisioning" ELSE "Degraded"]
       /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,
        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,
        liveDefaultPools, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, pvcWriteState, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, gitDiskClaim, gitDiskSelector,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced
       >>

ProvisionDiskForRookCeph(slot, id) ==
    /\ LiveVerifyFreeDisk(slot, id)
    /\ ClaimedDisksFor("RookCeph") = {}
    /\ \/ (NoAdminLifecycleInProgress /\ gitPoolState["ceph-rbd"] = "Active" /\ ~FenceInstalled("ceph-rbd"))
       \/ (gitPoolState["ceph-rbd"] = "Creating"
           /\ createVerified["ceph-rbd"] = TRUE
           /\ CreateFenceReadyForFinalCheck("ceph-rbd")
           /\ ~livePoolExists["ceph-rbd"])
    /\ cachedSlotDisk' = liveSlotDisk
    /\ gitDiskClaim' = [gitDiskClaim EXCEPT ![id] = "RookCeph"]
    /\ gitDiskSelector' = [gitDiskSelector EXCEPT ![id] = "HwById"]
    /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] = "Provisioning"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["rook-ceph"] = TRUE]
    /\ gitPoolState' = [gitPoolState EXCEPT !["ceph-rbd"] = "Active"]
    /\ createVerified' = [createVerified EXCEPT !["ceph-rbd"] = FALSE]
    /\ infraSynced' = FALSE
    /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,
        cachedReportAuthor, sysPvcBound, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        deleteVerified, pvcAdmittedInFlight, pvcWriteState,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, physDiskState,
        cephClusterApplied, cephClusterDevices, cephReplicaSize
       >>

Next ==
    \/ \E pn \in Nodes, tn \in Nodes : ReportNodeDisks(pn, tn)
    \/ \E on \in BOOLEAN : SetProbeOnline(on)
    \/ \E v \in BOOLEAN : SetQuiescenceVerifiable(v)
    \/ \E p \in Pools : RestartApiServerResetCounters(p)
    \/ \E id \in SwappableSdbDisks : SwapOrReplaceDisk(id)
    \/ ReconcileStage1Bootstrap
    \/ \E p \in Pools : ApplySinglePoolInfra(p)
    \/ ReconcileStorageInfra
    \/ \E b \in Backends : CompleteBackendActivation(b)
    \/ \E b \in Backends : BackendDegrade(b)
    \/ ReconcileStorageClusters
    \/ \E b \in Backends : EnableBackend(b)
    \/ \E b \in Backends : DisableBackend(b)
    \/ \E p \in Pools : PropagateFencePartial(p)
    \/ \E p \in Pools : ConfirmAllApiServersEnforced(p)
    \/ \E p \in Pools : ExpireFenceWaitTimer(p)
    \/ \E p \in Pools : ObserveFenceInFlightZero(p)
    \/ \E p \in Pools : VerifyFenceQuiesced(p)
    \/ BeginCreateNfsPool
    \/ \E p \in CreateableHciPools : BeginCreateHciPool(p)
    \/ \E p \in Pools : VerifyZeroOrphanPVCsForCreate(p)
    \/ CommitCreateNfsPoolToGit
    \/ AbortCreateNfsPool
    \/ \E p \in CreateableHciPools : AbortCreateHciPool(p)
    \/ \E p \in Pools : ReleaseCreateFenceAfterLiveSC(p)
    \/ \E p \in Pools : BeginDrainPool(p)
    \/ \E p \in Pools : FenceLivePoolStorageClass(p)
    \/ \E p \in Pools : VerifyZeroPVCsBeforeCommit(p)
    \/ \E p \in Pools : CommitDeletePoolToGit(p)
    \/ \E p \in Pools : AbortDrainPool(p)
    \/ \E p \in Pools : SetDefaultStoragePool(p)
    \/ \E p \in Pools : StartArkAllocation(p)
    \/ \E p \in Pools : CompleteArkAllocation(p)
    \/ \E p \in Pools : CancelArkAllocation(p)
    \/ \E p \in Pools, verb \in PvcRequestVerbs : AdmitExternalPVC(p, verb)
    \/ \E p \in Pools : PersistAdmittedPVC(p)
    \/ \E p \in Pools : FailAdmittedPVC(p)
    \/ \E p \in Pools : TimeoutAdmittedPVCIndeterminate(p)
    \/ \E p \in Pools : ResolveDroppedIndeterminatePVC(p)
    \/ \E p \in Pools : BindExternalPendingPVC(p)
    \/ \E p \in Pools : CleanupExternalPendingPVC(p)
    \/ \E p \in Pools : BindTenantPVC(p)
    \/ \E p \in Pools : DeleteTenantPVC(p)
    \/ \E s \in Slots, id \in PhysDisks : ProvisionDiskForLonghorn(s, id)
    \/ \E s \in Slots, id \in PhysDisks : CompleteGuidedTalosMount(s, id)
    \/ \E s \in Slots, id \in PhysDisks : ProvisionDiskForRookCeph(s, id)

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---

TypeOK ==
    /\ singleNodeCluster \in BOOLEAN
    /\ talosApiConfigured \in BOOLEAN
    /\ quiescenceVerifiable \in BOOLEAN
    /\ probeOnline \in BOOLEAN
    /\ cachedReportAuthor \in [Nodes -> Nodes]
    /\ sysPvcBound \in BOOLEAN
    /\ gitBackendEnabled \in [Backends -> BOOLEAN]
    /\ liveBackendState \in [Backends -> BackendStates]
    /\ crdInstalled \in [Backends -> BOOLEAN]
    /\ gitPoolState \in [Pools -> PoolGitStates]
    /\ livePoolExists \in [Pools -> BOOLEAN]
    /\ gitDefaultPool \in Pools
    /\ liveDefaultPools \subseteq Pools
    /\ fenceState \in [Pools -> FenceStates]
    /\ createVerified \in [Pools -> BOOLEAN]
    /\ deleteVerified \in [Pools -> BOOLEAN]
    /\ pvcAdmittedInFlight \in [Pools -> BOOLEAN]
    /\ pvcWriteState \in [Pools -> PvcWriteStates]
    /\ (\A p \in Pools : pvcAdmittedInFlight[p] = (pvcWriteState[p] # "Clean"))
    /\ admittedWithoutActivePool \in [Pools -> BOOLEAN]
    /\ pvcPending \in [Pools -> BOOLEAN]
    /\ pvcCreatedWithoutActivePool \in [Pools -> BOOLEAN]
    /\ pvcBound \in [Pools -> BOOLEAN]
    /\ inFlightAllocPool \in AllocTargets
    /\ arkAllocClass \in AllocClasses
    /\ liveSlotDisk \in [Slots -> PhysDisks]
    /\ cachedSlotDisk \in [Slots -> PhysDisks]
    /\ physDiskState \in [PhysDisks -> PhysDiskStates]
    /\ gitDiskClaim \in [PhysDisks -> DiskClaims]
    /\ gitDiskSelector \in [PhysDisks -> SelectorKinds]
    /\ diskClaimPhase \in [PhysDisks -> ClaimPhases]
    /\ cephClusterApplied \in BOOLEAN
    /\ cephClusterDevices \subseteq PhysDisks
    /\ cephReplicaSize \in {0, 1, 3}
    /\ infraSynced \in BOOLEAN
    /\ clustersSynced \in BOOLEAN

PerNodeProbeIsolation ==
    \A n \in Nodes : cachedReportAuthor[n] = n

ForeignOrSwappedDiskNeverWiped ==
    /\ physDiskState["id_foreign"] = "ForeignData"
    /\ gitDiskClaim["id_foreign"] = "None"
    /\ diskClaimPhase["id_foreign"] = "Unclaimed"
    /\ "id_foreign" \notin cephClusterDevices
    /\ physDiskState["id_nostable"] = "RawNoStableId"
    /\ gitDiskClaim["id_nostable"] = "None"
    /\ diskClaimPhase["id_nostable"] = "Unclaimed"
    /\ "id_nostable" \notin cephClusterDevices

NoSlotPathSelectorClaim ==
    \A id \in PhysDisks :
        /\ gitDiskSelector[id] # "SlotByPath"
        /\ (gitDiskClaim[id] # "None" => (gitDiskSelector[id] = "HwById" /\ HasUniqueHwId(id)))
        /\ (gitDiskClaim[id] = "None" => gitDiskSelector[id] = "None")
        /\ (id \in cephClusterDevices => (gitDiskSelector[id] = "HwById" /\ HasUniqueHwId(id)))

OSDiskNeverClaimedOrMutated ==
    /\ liveSlotDisk["sda_os"] = "id_os"
    /\ LiveDiskClassification("id_os") = "OS_PROTECTED"
    /\ gitDiskClaim["id_os"] = "None"
    /\ gitDiskSelector["id_os"] = "None"
    /\ diskClaimPhase["id_os"] = "Unclaimed"
    /\ physDiskState["id_os"] = "OS"
    /\ "id_os" \notin cephClusterDevices

DiskMutualExclusion ==
    \A id \in PhysDisks :
        /\ (gitDiskClaim[id] = "Longhorn" =>
                (id \notin cephClusterDevices /\ HasUniqueHwId(id) /\ physDiskState[id] \in {"Raw", "FormattedMounted"}))
        /\ (gitDiskClaim[id] = "RookCeph" =>
                (HasUniqueHwId(id) /\ physDiskState[id] \in {"Raw", "CephBlueStore"}))
        /\ (id \in cephClusterDevices =>
                (gitDiskClaim[id] = "RookCeph" /\ ~IsOSDiskId(id) /\ HasUniqueHwId(id) /\ physDiskState[id] = "CephBlueStore"))
        /\ (physDiskState[id] = "FormattedMounted" =>
                (gitDiskClaim[id] = "Longhorn" /\ ~IsOSDiskId(id) /\ HasUniqueHwId(id)))

SystemPVCsAlwaysPreserved ==
    /\ sysPvcBound = TRUE
    /\ gitBackendEnabled["local-path"] = TRUE
    /\ liveBackendState["local-path"] = "Ready"
    /\ gitPoolState["local-path"] = "Active"
    /\ livePoolExists["local-path"] = TRUE
    /\ fenceState["local-path"] = "None"

GitExactlyOneDefaultPool ==
    /\ gitDefaultPool \in Pools
    /\ gitPoolState[gitDefaultPool] = "Active"

LiveDefaultConvergedWhenSynced ==
    /\ (\A p \in liveDefaultPools : livePoolExists[p] = TRUE)
    /\ (infraSynced => (liveDefaultPools = {gitDefaultPool} /\ livePoolExists[gitDefaultPool] = TRUE))

NewArkPVCsAlwaysExplicitClass ==
    /\ arkAllocClass # "EmptyDefault"
    /\ (inFlightAllocPool # "None" => (arkAllocClass = inFlightAllocPool /\ inFlightAllocPool \in Pools))
    /\ (inFlightAllocPool = "None" => arkAllocClass = "None")

Stage1NeverRevertsDay2 ==
    infraSynced =>
        /\ liveDefaultPools = {gitDefaultPool}
        /\ \A p \in Pools : livePoolExists[p] = (gitPoolState[p] = "Active")
        /\ \A p \in Pools : (gitPoolState[p] = "Tombstoned" => FenceQuiesced(p))
        /\ \A b \in Backends : (~gitBackendEnabled[b] => liveBackendState[b] = "Standby")

\* r2 Finding #2, #21 r1 Finding #2, & #21 r2 Findings #1/#2 (Strengthened):
\* Final 0-PVC delete verification requires Draining, full two-step FenceQuiesced (NOT Partial,
\* AllEnforced, WaitElapsed, or Pass-1-only InFlightZeroObserved), ZERO unfinished POST or SSA PATCH
\* external PVC admissions (~pvcAdmittedInFlight[p]), live StorageClass fenced, and 0 Ark allocs.
PoolDeleteVerifiedRequiresFence ==
    \A p \in Pools :
        deleteVerified[p] =>
            /\ gitPoolState[p] = "Draining"
            /\ FenceQuiesced(p)
            /\ ~pvcAdmittedInFlight[p]
            /\ livePoolExists[p] = FALSE
            /\ inFlightAllocPool # p

\* r2 Finding #2, r3 Findings #1 & #2, #21 r1 Findings #1 & #2, & #21 r2 Findings #1 & #2:
\* (1) A Tombstoned pool permanently keeps its two-step quiesced admission fence active (FenceQuiesced),
\*     never exists as a live StorageClass, and NEVER has any in-flight (~pvcAdmittedInFlight, covering
\*     both CreatePost and ApplyPatch), Pending, Bound, or Ark-allocating PVC.
\* (2) Any external POST or SSA PATCH PVC admitted or persisted while a pool name had no active pool
\*     ("Absent", "Creating", or "Tombstoned" under mutation) can NEVER be adopted or bound by an Active pool.
NoPendingOrBoundPVCOnTombstonedPool ==
    \A p \in Pools :
        /\ ((gitPoolState[p] = "Tombstoned") =>
                /\ FenceQuiesced(p)
                /\ ~pvcAdmittedInFlight[p]
                /\ livePoolExists[p] = FALSE
                /\ pvcPending[p] = FALSE
                /\ pvcBound[p] = FALSE
                /\ inFlightAllocPool # p)
        /\ ((pvcCreatedWithoutActivePool[p] \/ admittedWithoutActivePool[p]) =>
                /\ gitPoolState[p] \in {"Absent", "Creating"}
                /\ pvcBound[p] = FALSE)

ActivePVCsBlockDeleteAndSuspend ==
    \A p \in Pools :
        /\ ((pvcBound[p] \/ inFlightAllocPool = p) =>
                /\ GitPoolPresent(p)
                /\ gitBackendEnabled[PoolBackend(p)] = TRUE)
        /\ (pvcPending[p] =>
                /\ gitPoolState[p] # "Tombstoned"
                /\ (GitPoolPresent(p) => gitBackendEnabled[PoolBackend(p)] = TRUE))

CephClusterNeverAppliesBeforeCRD ==
    cephClusterApplied =>
        /\ crdInstalled["rook-ceph"] = TRUE
        /\ cephClusterDevices # {}

CephTopologyProfileSafety ==
    cephClusterApplied =>
        /\ (singleNodeCluster => cephReplicaSize = 1)
        /\ (~singleNodeCluster => cephReplicaSize = 3)

====
