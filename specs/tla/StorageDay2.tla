---- MODULE StorageDay2 ----
EXTENDS Naturals, FiniteSets

VARIABLES
    singleNodeCluster,
    talosApiConfigured,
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
    pvcBound,
    inFlightAllocPool,
    arkAllocClass,
    liveSlotDisk,
    cachedSlotDisk,
    physDiskState,
    gitDiskClaim,
    diskClaimPhase,
    cephClusterApplied,
    cephClusterDevices,
    cephReplicaSize,
    infraSynced,
    clustersSynced

vars == <<
    singleNodeCluster,
    talosApiConfigured,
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
    pvcBound,
    inFlightAllocPool,
    arkAllocClass,
    liveSlotDisk,
    cachedSlotDisk,
    physDiskState,
    gitDiskClaim,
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
Slots == {"sda_os", "sdb", "sdc", "sdd"}
PhysDisks == {"id_os", "id_d1", "id_d2", "id_foreign", "id_nostable"}
SwappableSdbDisks == {"id_d1", "id_foreign"}

BackendStates == {"Standby", "Activating", "Ready", "Degraded"}
PoolGitStates == {"Absent", "Active", "Draining"}
AllocTargets == Pools \cup {"None"}
AllocClasses == Pools \cup {"None", "EmptyDefault"}
DiskClaims == {"None", "Longhorn", "RookCeph"}
ClaimPhases == {"Unclaimed", "AwaitingTalosMount", "Provisioning", "Ready", "Degraded"}
PhysDiskStates == {"OS", "Raw", "ForeignData", "RawNoStableId", "FormattedMounted", "CephBlueStore"}

IsOSDiskId(id) == (id = "id_os")
HasStableId(id) == (id \in {"id_os", "id_d1", "id_d2", "id_foreign"})
GitPoolExists(p) == (gitPoolState[p] # "Absent")

PoolBackend(p) ==
    CASE p = "local-path" -> "local-path"
      [] p = "nfs-nas" -> "nfs"
      [] p = "longhorn-rwx" -> "longhorn"
      [] p = "ceph-rbd" -> "rook-ceph"

ActivePvcPools ==
    {p \in Pools : pvcBound[p] = TRUE}

ClaimedDisksFor(claimKind) ==
    {id \in PhysDisks : gitDiskClaim[id] = claimKind}

PresentPhysDisks ==
    {liveSlotDisk[s] : s \in Slots}

ReadyLonghornDisks ==
    {id \in PhysDisks :
        gitDiskClaim[id] = "Longhorn" /\ physDiskState[id] = "FormattedMounted" /\ id \in PresentPhysDisks}

LiveDiskClassification(id) ==
    IF IsOSDiskId(id) \/ physDiskState[id] = "OS" THEN "OS_PROTECTED"
    ELSE IF physDiskState[id] = "FormattedMounted" /\ gitDiskClaim[id] = "Longhorn" THEN "MOUNTED_ARK"
    ELSE IF physDiskState[id] \in {"ForeignData", "CephBlueStore"} \/ gitDiskClaim[id] # "None" THEN "IN_USE"
    ELSE "FREE_RAW"

\* Live pre-apply re-verification via NodeDiskProbeService.ProbeNodeDisks:
\* Fails closed when probe is offline, when stable_id is unavailable, when the
\* physical disk currently in `slot` changed since the 15s cached report, or when
\* the disk is not genuinely FREE_RAW.
LiveVerifyFreeDisk(slot, id) ==
    /\ probeOnline = TRUE
    /\ slot \in Slots
    /\ slot # "sda_os"
    /\ id \in PhysDisks
    /\ HasStableId(id)
    /\ ~IsOSDiskId(id)
    /\ liveSlotDisk[slot] = id
    /\ physDiskState[id] = "Raw"
    /\ LiveDiskClassification(id) = "FREE_RAW"
    /\ gitDiskClaim[id] = "None"

Init ==
    /\ singleNodeCluster \in BOOLEAN
    /\ talosApiConfigured = ~singleNodeCluster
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
    /\ diskClaimPhase = [id \in PhysDisks |-> "Unclaimed"]
    /\ cephClusterApplied = FALSE
    /\ cephClusterDevices = {}
    /\ cephReplicaSize = 0
    /\ infraSynced = TRUE
    /\ clustersSynced = TRUE

\* --- Per-Node Probe Auth, Availability, & Physical Disk Hot-Swap (Finding #2) ---

\* NodeDiskProbeService.ReportNodeDisks: authenticated via K8s TokenReview
\* (aud: ark-disk-probe) + Pod-to-Node binding (pod.Spec.NodeName == req.NodeName).
ReportNodeDisks(podNode, targetNode) ==
    /\ podNode \in Nodes
    /\ targetNode \in Nodes
    /\ podNode = targetNode
    /\ (targetNode = "n1" => probeOnline = TRUE)
    /\ cachedReportAuthor' = [cachedReportAuthor EXCEPT ![targetNode] = podNode]
    /\ cachedSlotDisk' = IF targetNode = "n1" THEN liveSlotDisk ELSE cachedSlotDisk
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, sysPvcBound,
        gitBackendEnabled, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, physDiskState,
        gitDiskClaim, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

SetProbeOnline(online) ==
    /\ online \in BOOLEAN
    /\ probeOnline # online
    /\ (~online => (physDiskState["id_d1"] = "Raw" \/ physDiskState["id_d2"] = "Raw"))
    /\ probeOnline' = online
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, cachedReportAuthor, sysPvcBound,
        gitBackendEnabled, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

\* Hot-swap / physical replacement of bay sdb while unmounted on host:
\* Leaves cachedSlotDisk["sdb"] intentionally STALE until next ReportNodeDisks or ProbeNodeDisks!
SwapOrReplaceDisk(newId) ==
    /\ newId \in SwappableSdbDisks
    /\ liveSlotDisk["sdb"] # newId
    /\ physDiskState[liveSlotDisk["sdb"]] \in {"Raw", "ForeignData", "RawNoStableId"}
    /\ liveSlotDisk' = [liveSlotDisk EXCEPT !["sdb"] = newId]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, cachedSlotDisk, physDiskState,
        gitDiskClaim, diskClaimPhase, cephClusterApplied, cephClusterDevices,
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, gitDefaultPool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* --- Per-Object Non-Atomic Flux Apply & Full Retry for ./storage/infra (Finding #6) ---

\* Flux kustomize-controller applies ONE StorageClass default-annotation change and may be
\* interrupted mid-batch, transiently producing 0 or 2 live default StorageClasses while ~infraSynced!
ApplySinglePoolInfra(p) ==
    /\ ~infraSynced
    /\ gitPoolState[p] # "Draining"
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, gitDefaultPool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Flux completes/retries applying remaining ./storage/infra objects.
\* Pools in "Draining" carry ssa: Ignore so Flux preserves their live fence!
ReconcileStorageInfra ==
    /\ livePoolExists' = [p \in Pools |->
        IF gitPoolState[p] = "Active" THEN TRUE
        ELSE IF gitPoolState[p] = "Absent" THEN FALSE
        ELSE livePoolExists[p]]
    /\ liveDefaultPools' = {gitDefaultPool}
    /\ liveBackendState' = [b \in Backends |->
        IF b = "local-path" THEN "Ready"
        ELSE IF ~gitBackendEnabled[b] THEN "Standby"
        ELSE IF liveBackendState[b] = "Standby" THEN "Activating"
        ELSE liveBackendState[b]]
    /\ infraSynced' = (\A p \in Pools : gitPoolState[p] # "Draining")
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, crdInstalled, gitPoolState,
        gitDefaultPool, pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk,
        cachedSlotDisk, physDiskState, gitDiskClaim, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

CompleteBackendActivation(b) ==
    /\ b # "local-path"
    /\ gitBackendEnabled[b] = TRUE
    /\ liveBackendState[b] \in {"Activating", "Degraded"}
    /\ liveBackendState' = [liveBackendState EXCEPT ![b] = "Ready"]
    /\ crdInstalled' = [crdInstalled EXCEPT ![b] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, gitPoolState, livePoolExists,
        gitDefaultPool, liveDefaultPools, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        diskClaimPhase, cephClusterApplied, cephClusterDevices, cephReplicaSize,
        infraSynced, clustersSynced
       >>

BackendDegrade(b) ==
    /\ b # "local-path"
    /\ infraSynced
    /\ clustersSynced
    /\ gitBackendEnabled[b] = TRUE
    /\ liveBackendState[b] = "Ready"
    /\ (\A b2 \in Backends : liveBackendState[b2] # "Degraded")
    /\ liveBackendState' = [liveBackendState EXCEPT ![b] = "Degraded"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Flux Day-2 Kustomization 2: ark-storage-clusters (./storage/clusters) ---
\* CephCluster mounts devices strictly by /dev/disk/by-id/<stable_id> (NEVER bare /dev/sdb!):
\* if a claimed disk was swapped out before OSD prepare, the foreign replacement disk is NEVER wiped.
ReconcileStorageClusters ==
    /\ (\A b \in {"longhorn", "rook-ceph"} :
            (ClaimedDisksFor(IF b = "longhorn" THEN "Longhorn" ELSE "RookCeph") # {}) =>
                crdInstalled[b] = TRUE)
    /\ LET cephClaimed == ClaimedDisksFor("RookCeph")
           presentCeph == {id \in cephClaimed : id \in PresentPhysDisks}
       IN
       /\ IF cephClaimed # {}
          THEN /\ crdInstalled["rook-ceph"] = TRUE
               /\ liveBackendState["rook-ceph"] = "Ready"
               /\ IF presentCeph # {}
                  THEN /\ cephClusterApplied' = TRUE
                       /\ cephClusterDevices' = presentCeph
                       /\ cephReplicaSize' = IF singleNodeCluster THEN 1 ELSE 3
                       /\ physDiskState' = [id \in PhysDisks |->
                            IF id \in presentCeph THEN "CephBlueStore" ELSE physDiskState[id]]
                  ELSE /\ UNCHANGED <<cephClusterApplied, cephClusterDevices, cephReplicaSize, physDiskState>>
          ELSE /\ UNCHANGED <<cephClusterApplied, cephClusterDevices, cephReplicaSize, physDiskState>>
       /\ diskClaimPhase' = [id \in PhysDisks |->
            IF gitDiskClaim[id] = "RookCeph" /\ liveBackendState["rook-ceph"] = "Ready"
            THEN (IF id \in PresentPhysDisks THEN "Ready" ELSE "Degraded")
            ELSE IF gitDiskClaim[id] = "Longhorn" /\ physDiskState[id] = "FormattedMounted" /\ liveBackendState["longhorn"] = "Ready"
            THEN (IF id \in PresentPhysDisks THEN "Ready" ELSE "Degraded")
            ELSE diskClaimPhase[id]]
    /\ clustersSynced' = TRUE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        gitDiskClaim, infraSynced
       >>

\* --- Pillar 2 (Stage 1): Backends, Pools, 2-Phase Drain Delete, & Explicit Class Pinning ---

EnableBackend(b) ==
    /\ b = "nfs"
    /\ gitBackendEnabled[b] = FALSE
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = TRUE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, clustersSynced
       >>

DisableBackend(b) ==
    /\ b # "local-path"
    /\ gitBackendEnabled[b] = TRUE
    /\ \A p \in Pools : PoolBackend(p) = b =>
        (gitPoolState[p] = "Absent" /\ ~livePoolExists[p] /\ ~pvcBound[p] /\ inFlightAllocPool # p /\ gitDefaultPool # p)
    /\ (b = "longhorn" => ClaimedDisksFor("Longhorn") = {})
    /\ (b = "rook-ceph" => (ClaimedDisksFor("RookCeph") = {} /\ ~cephClusterApplied))
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, clustersSynced
       >>

CreateNfsPool ==
    /\ gitPoolState["nfs-nas"] = "Absent"
    /\ ~livePoolExists["nfs-nas"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["nfs"] = TRUE]
    /\ gitPoolState' = [gitPoolState EXCEPT !["nfs-nas"] = "Active"]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        diskClaimPhase, cephClusterApplied, cephClusterDevices, cephReplicaSize,
        clustersSynced
       >>

\* 2-Phase Safe DeleteStoragePool (Finding #1 — NO force=true):
\* Step (a) BeginDrainPool: marks pool Draining, blocking new Ark allocations.
BeginDrainPool(p) ==
    /\ p # "local-path"
    /\ gitPoolState[p] = "Active"
    /\ (\A q \in Pools : gitPoolState[q] # "Draining")
    /\ gitDefaultPool # p
    /\ p \notin liveDefaultPools
    /\ pvcBound[p] = FALSE
    /\ inFlightAllocPool # p
    /\ (p = "longhorn-rwx" => ClaimedDisksFor("Longhorn") = {})
    /\ (p = "ceph-rbd" => (ClaimedDisksFor("RookCeph") = {} /\ ~cephClusterApplied))
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Draining"]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* Steps (b)+(c) FenceLivePoolStorageClass: after confirming 0 in-flight Ark allocations,
\* deletes live StorageClass while retaining gitPoolState[p] = "Draining" (GitPoolExists = TRUE).
FenceLivePoolStorageClass(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ livePoolExists[p] = TRUE
    /\ inFlightAllocPool # p
    /\ p \notin liveDefaultPools
    /\ livePoolExists' = [livePoolExists EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* Step (d1) FinalizeDeletePool: re-verifies live StorageClass is fenced AND 0 PVCs
\* AND 0 pending allocations; commits pool removal from state.git.
FinalizeDeletePool(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ livePoolExists[p] = FALSE
    /\ pvcBound[p] = FALSE
    /\ inFlightAllocPool # p
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Absent"]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* Step (d2) AbortDrainPool: if an out-of-band PVC bound while livePoolExists[p] = TRUE,
\* aborts drain back to Active (POOL_HAS_ACTIVE_PVCS) and lets Flux restore livePoolExists.
AbortDrainPool(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ (pvcBound[p] = TRUE \/ inFlightAllocPool = p)
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Active"]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, clustersSynced
       >>

SetDefaultStoragePool(p) ==
    /\ gitPoolState[p] = "Active"
    /\ livePoolExists[p] = TRUE
    /\ gitDefaultPool # p
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ gitDefaultPool' = p
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* Ark-managed allocation (CreateVolume / Golden DataVolume / VM boot disk):
\* Blocked when pool is Draining; ALWAYS pins explicit non-empty storageClassName = p!
StartArkAllocation(p) ==
    /\ inFlightAllocPool = "None"
    /\ gitPoolState[p] = "Active"
    /\ livePoolExists[p] = TRUE
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ ActivePvcPools = {}
    /\ inFlightAllocPool' = p
    /\ arkAllocClass' = p
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

CompleteArkAllocation(p) ==
    /\ inFlightAllocPool = p
    /\ arkAllocClass = p
    /\ livePoolExists[p] = TRUE
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ ActivePvcPools = {}
    /\ inFlightAllocPool' = "None"
    /\ arkAllocClass' = "None"
    /\ pvcBound' = [pvcBound EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

CancelArkAllocation(p) ==
    /\ inFlightAllocPool = p
    /\ inFlightAllocPool' = "None"
    /\ arkAllocClass' = "None"
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Out-of-band / live K8s PVC binding: gated on livePoolExists[p] = TRUE (NOT gitPoolState!),
\* so a PVC CAN bind after BeginDrainPool before FenceLivePoolStorageClass deletes the StorageClass!
BindTenantPVC(p) ==
    /\ livePoolExists[p] = TRUE
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ ActivePvcPools = {}
    /\ inFlightAllocPool = "None"
    /\ pvcBound' = [pvcBound EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

DeleteTenantPVC(p) ==
    /\ pvcBound[p] = TRUE
    /\ pvcBound' = [pvcBound EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Pillar 3 (Stage 2): HCI Node Free-Disk Expansion with Live Pre-Apply Re-Verification ---

ProvisionDiskForLonghorn(slot, id) ==
    /\ LiveVerifyFreeDisk(slot, id)
    /\ ClaimedDisksFor("Longhorn") = {}
    /\ gitPoolState["longhorn-rwx"] # "Draining"
    /\ cachedSlotDisk' = [cachedSlotDisk EXCEPT ![slot] = liveSlotDisk[slot]]
    /\ gitDiskClaim' = [gitDiskClaim EXCEPT ![id] = "Longhorn"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["longhorn"] = TRUE]
    /\ gitPoolState' = [gitPoolState EXCEPT !["longhorn-rwx"] = "Active"]
    /\ IF talosApiConfigured
       THEN /\ physDiskState' = [physDiskState EXCEPT ![id] = "FormattedMounted"]
            /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] = "Provisioning"]
       ELSE /\ UNCHANGED physDiskState
            /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] = "AwaitingTalosMount"]
    /\ infraSynced' = FALSE
    /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cephClusterApplied, cephClusterDevices,
        cephReplicaSize
       >>

\* Guided Talos mount completion: UserVolumeConfig CEL matches stable_id + size (never bare /dev/sdb),
\* AND control-plane runs live ProbeNodeDisks re-verification before registering Longhorn!
CompleteGuidedTalosMount(slot, id) ==
    /\ gitDiskClaim[id] = "Longhorn"
    /\ diskClaimPhase[id] = "AwaitingTalosMount"
    /\ probeOnline = TRUE
    /\ slot \in Slots
    /\ slot # "sda_os"
    /\ HasStableId(id)
    /\ ~IsOSDiskId(id)
    /\ liveSlotDisk[slot] = id
    /\ physDiskState[id] = "Raw"
    /\ cachedSlotDisk' = [cachedSlotDisk EXCEPT ![slot] = id]
    /\ physDiskState' = [physDiskState EXCEPT ![id] = "FormattedMounted"]
    /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] = "Provisioning"]
    /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, gitDiskClaim,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced
       >>

ProvisionDiskForRookCeph(slot, id) ==
    /\ LiveVerifyFreeDisk(slot, id)
    /\ ClaimedDisksFor("RookCeph") = {}
    /\ gitPoolState["ceph-rbd"] # "Draining"
    /\ cachedSlotDisk' = [cachedSlotDisk EXCEPT ![slot] = liveSlotDisk[slot]]
    /\ gitDiskClaim' = [gitDiskClaim EXCEPT ![id] = "RookCeph"]
    /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] = "Provisioning"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["rook-ceph"] = TRUE]
    /\ gitPoolState' = [gitPoolState EXCEPT !["ceph-rbd"] = "Active"]
    /\ infraSynced' = FALSE
    /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, physDiskState, cephClusterApplied,
        cephClusterDevices, cephReplicaSize
       >>

Next ==
    \/ \E pn \in Nodes, tn \in Nodes : ReportNodeDisks(pn, tn)
    \/ \E on \in BOOLEAN : SetProbeOnline(on)
    \/ \E id \in SwappableSdbDisks : SwapOrReplaceDisk(id)
    \/ ReconcileStage1Bootstrap
    \/ \E p \in Pools : ApplySinglePoolInfra(p)
    \/ ReconcileStorageInfra
    \/ \E b \in Backends : CompleteBackendActivation(b)
    \/ \E b \in Backends : BackendDegrade(b)
    \/ ReconcileStorageClusters
    \/ \E b \in Backends : EnableBackend(b)
    \/ \E b \in Backends : DisableBackend(b)
    \/ CreateNfsPool
    \/ \E p \in Pools : BeginDrainPool(p)
    \/ \E p \in Pools : FenceLivePoolStorageClass(p)
    \/ \E p \in Pools : FinalizeDeletePool(p)
    \/ \E p \in Pools : AbortDrainPool(p)
    \/ \E p \in Pools : SetDefaultStoragePool(p)
    \/ \E p \in Pools : StartArkAllocation(p)
    \/ \E p \in Pools : CompleteArkAllocation(p)
    \/ \E p \in Pools : CancelArkAllocation(p)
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
    /\ pvcBound \in [Pools -> BOOLEAN]
    /\ inFlightAllocPool \in AllocTargets
    /\ arkAllocClass \in AllocClasses
    /\ liveSlotDisk \in [Slots -> PhysDisks]
    /\ cachedSlotDisk \in [Slots -> PhysDisks]
    /\ physDiskState \in [PhysDisks -> PhysDiskStates]
    /\ gitDiskClaim \in [PhysDisks -> DiskClaims]
    /\ diskClaimPhase \in [PhysDisks -> ClaimPhases]
    /\ cephClusterApplied \in BOOLEAN
    /\ cephClusterDevices \subseteq PhysDisks
    /\ cephReplicaSize \in {0, 1, 3}
    /\ infraSynced \in BOOLEAN
    /\ clustersSynced \in BOOLEAN

\* Finding #2a: Probe pod on node A can never overwrite node B's disk inventory report.
PerNodeProbeIsolation ==
    \A n \in Nodes : cachedReportAuthor[n] = n

\* Finding #2b: Swapped-in foreign disks and disks without stable IDs are NEVER claimed or wiped.
ForeignOrSwappedDiskNeverWiped ==
    /\ physDiskState["id_foreign"] = "ForeignData"
    /\ gitDiskClaim["id_foreign"] = "None"
    /\ diskClaimPhase["id_foreign"] = "Unclaimed"
    /\ "id_foreign" \notin cephClusterDevices
    /\ physDiskState["id_nostable"] = "RawNoStableId"
    /\ gitDiskClaim["id_nostable"] = "None"
    /\ diskClaimPhase["id_nostable"] = "Unclaimed"
    /\ "id_nostable" \notin cephClusterDevices

\* Hardware Safety 1: OS disk (STATE/EPHEMERAL/boot) is NEVER selectable, mounted, formatted, or claimed.
OSDiskNeverClaimedOrMutated ==
    /\ liveSlotDisk["sda_os"] = "id_os"
    /\ LiveDiskClassification("id_os") = "OS_PROTECTED"
    /\ gitDiskClaim["id_os"] = "None"
    /\ diskClaimPhase["id_os"] = "Unclaimed"
    /\ physDiskState["id_os"] = "OS"
    /\ "id_os" \notin cephClusterDevices

\* Hardware Safety 2: Mutual exclusion & stable-ID requirement across Longhorn and Rook-Ceph claims.
DiskMutualExclusion ==
    \A id \in PhysDisks :
        /\ (gitDiskClaim[id] = "Longhorn" =>
                (id \notin cephClusterDevices /\ HasStableId(id) /\ physDiskState[id] \in {"Raw", "FormattedMounted"}))
        /\ (gitDiskClaim[id] = "RookCeph" =>
                (HasStableId(id) /\ physDiskState[id] \in {"Raw", "CephBlueStore"}))
        /\ (id \in cephClusterDevices =>
                (gitDiskClaim[id] = "RookCeph" /\ ~IsOSDiskId(id) /\ HasStableId(id) /\ physDiskState[id] = "CephBlueStore"))
        /\ (physDiskState[id] = "FormattedMounted" =>
                (gitDiskClaim[id] = "Longhorn" /\ ~IsOSDiskId(id) /\ HasStableId(id)))

\* Core Preservation: ark-state-git & ark-tls-ca PVCs and local-path backend/pool are never disrupted.
SystemPVCsAlwaysPreserved ==
    /\ sysPvcBound = TRUE
    /\ gitBackendEnabled["local-path"] = TRUE
    /\ liveBackendState["local-path"] = "Ready"
    /\ gitPoolState["local-path"] = "Active"
    /\ livePoolExists["local-path"] = TRUE

\* Finding #6a: Git state ALWAYS holds a single active default pool.
GitExactlyOneDefaultPool ==
    /\ gitDefaultPool \in Pools
    /\ gitPoolState[gitDefaultPool] = "Active"

\* Finding #6b: Live default StorageClasses may transiently be 0 or 2 during per-object Flux apply,
\* and MUST converge to {gitDefaultPool} whenever infraSynced = TRUE.
LiveDefaultConvergedWhenSynced ==
    /\ (\A p \in liveDefaultPools : livePoolExists[p] = TRUE)
    /\ (infraSynced => (liveDefaultPools = {gitDefaultPool} /\ livePoolExists[gitDefaultPool] = TRUE))

\* Finding #6c: Every Ark-managed PVC/DataVolume pins an explicit non-empty storageClassName.
NewArkPVCsAlwaysExplicitClass ==
    /\ arkAllocClass # "EmptyDefault"
    /\ (inFlightAllocPool # "None" => (arkAllocClass = inFlightAllocPool /\ inFlightAllocPool \in Pools))
    /\ (inFlightAllocPool = "None" => arkAllocClass = "None")

\* Flux Ownership Isolation: once ark-storage-infra syncs, periodic Stage 1 resyncs NEVER revert Day-2 state.
Stage1NeverRevertsDay2 ==
    infraSynced =>
        /\ liveDefaultPools = {gitDefaultPool}
        /\ \A p \in Pools : livePoolExists[p] = (gitPoolState[p] = "Active")
        /\ \A b \in Backends : (~gitBackendEnabled[b] => liveBackendState[b] = "Standby")

\* Finding #1: No pool with bound PVCs or in-flight allocations is ever deleted from Git,
\* and its CSI backend is never disabled.
ActivePVCsBlockDeleteAndSuspend ==
    \A p \in Pools :
        (pvcBound[p] \/ inFlightAllocPool = p) =>
            /\ GitPoolExists(p)
            /\ gitBackendEnabled[PoolBackend(p)] = TRUE

\* Flux CRD Split Safety: CephCluster is never applied before rook-ceph HelmRelease installs ceph.rook.io CRDs.
CephClusterNeverAppliesBeforeCRD ==
    cephClusterApplied =>
        /\ crdInstalled["rook-ceph"] = TRUE
        /\ cephClusterDevices # {}

\* Single-Node Lab vs Multi-Node HA Replication Safety.
CephTopologyProfileSafety ==
    cephClusterApplied =>
        /\ (singleNodeCluster => cephReplicaSize = 1)
        /\ (~singleNodeCluster => cephReplicaSize = 3)

====
