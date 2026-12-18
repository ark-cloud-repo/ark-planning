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
    admissionFenceActive,
    deleteVerified,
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
    admissionFenceActive,
    deleteVerified,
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
Slots == {"sda_os", "sdb", "sdc", "sdd"}
PhysDisks == {"id_os", "id_d1", "id_d2", "id_foreign", "id_nostable"}
SwappableSdbDisks == {"id_d1", "id_foreign"}

BackendStates == {"Standby", "Activating", "Ready", "Degraded"}
PoolGitStates == {"Absent", "Active", "Draining", "Tombstoned"}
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

PoolBackend(p) ==
    CASE p = "local-path" -> "local-path"
      [] p = "nfs-nas" -> "nfs"
      [] p = "longhorn-rwx" -> "longhorn"
      [] p = "ceph-rbd" -> "rook-ceph"

ActivePvcPools ==
    {p \in Pools : pvcBound[p] = TRUE \/ pvcPending[p] = TRUE}

ClaimedDisksFor(claimKind) ==
    {id \in PhysDisks : gitDiskClaim[id] = claimKind}

PresentPhysDisks ==
    {liveSlotDisk[s] : s \in Slots}

\* Runtime device resolution for Rook-Ceph OSD prepare and Talos UserVolumeConfig CEL:
\* - "HwById" (/dev/disk/by-id/<wwn-or-unique-serial>, disk.wwid / disk.serial + disk.size):
\*   matches ONLY physical disk `d` currently present on the node with `d = claimedId`,
\*   `HasUniqueHwId(d)`, and `DiskSize(d) = expectedSize` (returns {} if swapped out!).
\* - "SlotByPath" (/dev/disk/by-path/<bus_path>, disk.bus_path + disk.size):
\*   resolves via `liveSlotDisk[slot]` + `SlotBusPath(slot)` + `expectedSize`, which hits
\*   "id_foreign" after a same-slot, same-size swap in bay "sdb" (forbidden in Ark; modeled
\*   explicitly so negative mutations SMUT-1 and SMUT-2 prove why by-path/bus_path is banned).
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

\* Live pre-apply re-verification via NodeDiskProbeService.ProbeNodeDisks:
\* Fails closed when probe is offline, when unique hardware WWN/serial is unavailable
\* (bus_path fallback is strictly banned!), when the physical disk currently in `slot`
\* changed, or when the disk is not genuinely FREE_RAW.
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
    /\ admissionFenceActive = [p \in Pools |-> FALSE]
    /\ deleteVerified = [p \in Pools |-> FALSE]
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

\* --- Per-Node Probe Auth, Availability, & Same-Slot Same-Size Hot-Swap (r1 #2, r2 #1) ---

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
        livePoolExists, gitDefaultPool, liveDefaultPools, admissionFenceActive,
        deleteVerified, pvcPending, pvcCreatedWithoutActivePool, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

SetProbeOnline(online) ==
    /\ online \in BOOLEAN
    /\ probeOnline # online
    /\ (~online =>
            /\ infraSynced
            /\ gitPoolState["nfs-nas"] = "Absent"
            /\ ActivePvcPools = {}
            /\ inFlightAllocPool = "None"
            /\ (physDiskState["id_d1"] = "Raw" \/ physDiskState["id_d2"] = "Raw"))
    /\ probeOnline' = online
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, cachedReportAuthor, sysPvcBound,
        gitBackendEnabled, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, admissionFenceActive,
        deleteVerified, pvcPending, pvcCreatedWithoutActivePool, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Same-slot, same-size hot-swap / physical replacement of bay "sdb" while unmounted on host:
\* Swaps "id_d1" (100 GiB) <-> "id_foreign" (100 GiB) in the exact same bay "sdb"
\* (preserving SlotBusPath("sdb") and DiskSize = 100), including AFTER Rook-Ceph claim commit
\* or AFTER guided Talos patch issuance ("AwaitingTalosMount") before mount/OSD prepare!
SwapOrReplaceDisk(newId) ==
    /\ newId \in SwappableSdbDisks
    /\ liveSlotDisk["sdb"] # newId
    /\ DiskSize(liveSlotDisk["sdb"]) = DiskSize(newId)
    /\ physDiskState[liveSlotDisk["sdb"]] \in {"Raw", "ForeignData", "RawNoStableId"}
    /\ liveSlotDisk' = [liveSlotDisk EXCEPT !["sdb"] = newId]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, deleteVerified, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        cachedSlotDisk, physDiskState, gitDiskClaim, gitDiskSelector,
        diskClaimPhase, cephClusterApplied, cephClusterDevices, cephReplicaSize,
        infraSynced, clustersSynced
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
        gitPoolState, gitDefaultPool, admissionFenceActive, deleteVerified,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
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
        gitPoolState, gitDefaultPool, admissionFenceActive, deleteVerified,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Flux completes/retries applying remaining ./storage/infra objects (including ./storage/infra/tombstones).
\* Pools in "Draining" carry ssa: Ignore so Flux preserves their live StorageClass fence;
\* Pools in "Tombstoned" persist ValidatingAdmissionPolicy/ark-pvc-fence-<pool> permanently!
ReconcileStorageInfra ==
    /\ livePoolExists' = [p \in Pools |->
        IF gitPoolState[p] = "Active" THEN TRUE
        ELSE IF gitPoolState[p] \in {"Absent", "Tombstoned"} THEN FALSE
        ELSE livePoolExists[p]]
    /\ liveDefaultPools' = {gitDefaultPool}
    /\ admissionFenceActive' = [p \in Pools |->
        IF gitPoolState[p] = "Tombstoned" THEN TRUE
        ELSE admissionFenceActive[p]]
    /\ liveBackendState' = [b \in Backends |->
        IF b = "local-path" THEN "Ready"
        ELSE IF ~gitBackendEnabled[b] THEN "Standby"
        ELSE IF liveBackendState[b] = "Standby" THEN "Activating"
        ELSE liveBackendState[b]]
    /\ infraSynced' = (\A p \in Pools : gitPoolState[p] # "Draining")
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, crdInstalled, gitPoolState,
        gitDefaultPool, deleteVerified, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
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
        gitDefaultPool, liveDefaultPools, admissionFenceActive, deleteVerified,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

BackendDegrade(b) ==
    /\ b # "local-path"
    /\ infraSynced
    /\ clustersSynced
    /\ gitBackendEnabled[b] = TRUE
    /\ (\E p \in Pools : PoolBackend(p) = b /\ gitPoolState[p] = "Active")
    /\ liveBackendState[b] = "Ready"
    /\ (\A b2 \in Backends : liveBackendState[b2] # "Degraded")
    /\ liveBackendState' = [liveBackendState EXCEPT ![b] = "Degraded"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, admissionFenceActive,
        deleteVerified, pvcPending, pvcCreatedWithoutActivePool, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* --- Flux Day-2 Kustomization 2: ark-storage-clusters (./storage/clusters) ---
\* CephCluster resolves devices strictly via ResolveClaimTarget(gitDiskSelector[id], ...)
\* using /dev/disk/by-id/<wwn-or-unique-serial> ("HwById", NEVER /dev/disk/by-path or bare sdb!):
\* if a claimed disk is replaced in the same slot by a same-size foreign disk before OSD prepare,
\* ResolveClaimTarget("HwById", ...) returns {}, "id_foreign" is untouched, and the claim becomes "Degraded".
ReconcileStorageClusters ==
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, deleteVerified, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, gitDiskClaim, gitDiskSelector, infraSynced
       >>

\* --- Pillar 2 (Stage 1): Backends, Pools, Admission-Fenced Drain + Tombstone, & Explicit Class Pinning ---

EnableBackend(b) ==
    /\ b = "nfs"
    /\ (\A q \in Pools : gitPoolState[q] # "Draining")
    /\ gitBackendEnabled[b] = FALSE
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = TRUE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, admissionFenceActive,
        deleteVerified, pvcPending, pvcCreatedWithoutActivePool, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

DisableBackend(b) ==
    /\ b # "local-path"
    /\ (\A q \in Pools : gitPoolState[q] # "Draining")
    /\ gitBackendEnabled[b] = TRUE
    /\ \A p \in Pools : PoolBackend(p) = b =>
        (gitPoolState[p] \in {"Absent", "Tombstoned"}
         /\ ~livePoolExists[p]
         /\ ~pvcBound[p]
         /\ ~pvcPending[p]
         /\ inFlightAllocPool # p
         /\ gitDefaultPool # p)
    /\ (b = "longhorn" => ClaimedDisksFor("Longhorn") = {})
    /\ (b = "rook-ceph" => (ClaimedDisksFor("RookCeph") = {} /\ ~cephClusterApplied))
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, admissionFenceActive,
        deleteVerified, pvcPending, pvcCreatedWithoutActivePool, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* CreateStoragePool ("nfs-nas"):
\* Strictly rejects "Tombstoned" pool names (POOL_NAME_TOMBSTONED — permanent non-reuse policy)
\* AND rejects brand-new ("Absent") names that already have pre-existing orphan Pending/Bound PVCs
\* (POOL_NAME_HAS_ORPHAN_PVCS).
CreateNfsPool ==
    /\ (\A q \in Pools : gitPoolState[q] # "Draining")
    /\ gitPoolState["nfs-nas"] = "Absent"
    /\ ~admissionFenceActive["nfs-nas"]
    /\ ~livePoolExists["nfs-nas"]
    /\ ~pvcPending["nfs-nas"]
    /\ ~pvcBound["nfs-nas"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["nfs"] = TRUE]
    /\ gitPoolState' = [gitPoolState EXCEPT !["nfs-nas"] = "Active"]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, admissionFenceActive, deleteVerified,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Multi-Stage Safe DeleteStoragePool (r1 #1 & r2 #2 — NO force=true, Admission-Fenced + Tombstoned):
\* Step (a) BeginDrainPool: marks pool Draining (ssa: Ignore), blocking new Ark allocations.
BeginDrainPool(p) ==
    /\ p # "local-path"
    /\ gitPoolState[p] = "Active"
    /\ livePoolExists[p] = TRUE
    /\ (\A q \in Pools : gitPoolState[q] # "Draining")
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, admissionFenceActive,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Step (b) ActivatePvcAdmissionFence: installs ValidatingAdmissionPolicy + Binding
\* (ark-pvc-fence-<pool>, failurePolicy: Fail) and verifies active enforcement via DryRun PVC create,
\* blocking ALL new external Pending/Immediate PVC creations targeting storageClassName == p.
ActivatePvcAdmissionFence(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ ~admissionFenceActive[p]
    /\ admissionFenceActive' = [admissionFenceActive EXCEPT ![p] = TRUE]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Step (c) FenceLivePoolStorageClass: after admission fence is active and 0 in-flight Ark allocations
\* remain, deletes live StorageClass/<pool> so already-admitted Pending PVCs cannot newly bind.
FenceLivePoolStorageClass(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ admissionFenceActive[p] = TRUE
    /\ livePoolExists[p] = TRUE
    /\ inFlightAllocPool # p
    /\ p \notin liveDefaultPools
    /\ livePoolExists' = [livePoolExists EXCEPT ![p] = FALSE]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, gitDefaultPool, liveDefaultPools, admissionFenceActive,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Step (d) VerifyZeroPVCsBeforeCommit (SEPARATE transition before Git commit!):
\* Executes non-cached quorum List(PVC, ResourceVersion: "") across all namespaces verifying
\* 0 Bound, 0 Pending, and 0 in-flight allocations while both fences are active.
VerifyZeroPVCsBeforeCommit(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ admissionFenceActive[p] = TRUE
    /\ ~livePoolExists[p]
    /\ ~deleteVerified[p]
    /\ inFlightAllocPool # p
    /\ ~pvcBound[p]
    /\ ~pvcPending[p]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, pvcPending, pvcCreatedWithoutActivePool, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Step (e1) CommitDeletePoolToGit (SEPARATE transition after VerifyZeroPVCsBeforeCommit!):
\* Deletes storage/infra/pools/<pool>.yaml AND writes storage/infra/tombstones/<pool>.yaml
\* persisting ValidatingAdmissionPolicy/ark-pvc-fence-<pool> permanently ("Tombstoned").
CommitDeletePoolToGit(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ deleteVerified[p] = TRUE
    /\ admissionFenceActive[p] = TRUE
    /\ ~livePoolExists[p]
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Tombstoned"]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, admissionFenceActive,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Step (e2) AbortDrainPool: if any Bound, Pending, or in-flight PVC exists during Draining,
\* removes the temporary admission fence and restores the pool to Active so Flux restores StorageClass.
AbortDrainPool(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ (pvcBound[p] = TRUE \/ pvcPending[p] = TRUE \/ inFlightAllocPool = p)
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Active"]
    /\ admissionFenceActive' = [admissionFenceActive EXCEPT ![p] = FALSE]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

SetDefaultStoragePool(p) ==
    /\ (\A q \in Pools : gitPoolState[q] # "Draining")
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
        gitPoolState, livePoolExists, liveDefaultPools, admissionFenceActive,
        deleteVerified, pvcPending, pvcCreatedWithoutActivePool, pvcBound,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* Ark-managed allocation (CreateVolume / Golden DataVolume / VM boot disk):
\* Blocked when pool is Draining/Tombstoned or fenced; ALWAYS pins explicit non-empty storageClassName = p!
StartArkAllocation(p) ==
    /\ inFlightAllocPool = "None"
    /\ gitPoolState[p] = "Active"
    /\ ~admissionFenceActive[p]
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
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, deleteVerified, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

CompleteArkAllocation(p) ==
    /\ inFlightAllocPool = p
    /\ arkAllocClass = p
    /\ ~admissionFenceActive[p]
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
        admissionFenceActive, deleteVerified, pvcPending,
        pvcCreatedWithoutActivePool, liveSlotDisk, cachedSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

CancelArkAllocation(p) ==
    /\ inFlightAllocPool = p
    /\ inFlightAllocPool' = "None"
    /\ arkAllocClass' = "None"
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, deleteVerified, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Out-of-band external Pending PVC creation (kubectl / Helm / external controller):
\* In Kubernetes, creating a PVC with explicit spec.storageClassName == p does NOT require
\* StorageClass/p to exist or its CSI backend to be Ready! Only an active admission-stage
\* ValidatingAdmissionPolicy (admissionFenceActive[p] = TRUE) blocks it at kube-apiserver CREATE.
CreateExternalPendingPVC(p) ==
    /\ ~admissionFenceActive[p]
    /\ (\A q \in Pools : ~pvcBound[q] /\ ~pvcPending[q])
    /\ inFlightAllocPool = "None"
    /\ pvcPending' = [pvcPending EXCEPT ![p] = TRUE]
    /\ pvcCreatedWithoutActivePool' = [pvcCreatedWithoutActivePool EXCEPT
        ![p] = (gitPoolState[p] \in {"Absent", "Tombstoned"})]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, deleteVerified, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Dynamic provisioning / binding of an already-admitted Pending PVC once live StorageClass
\* and CSI backend are Ready:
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, deleteVerified, pvcCreatedWithoutActivePool,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Cleanup / deletion of an unmounted external Pending PVC:
CleanupExternalPendingPVC(p) ==
    /\ pvcPending[p] = TRUE
    /\ pvcPending' = [pvcPending EXCEPT ![p] = FALSE]
    /\ pvcCreatedWithoutActivePool' = [pvcCreatedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, deleteVerified, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Out-of-band immediate PVC create + bind when live StorageClass and backend are Ready
\* and admission fence is NOT active:
BindTenantPVC(p) ==
    /\ ~admissionFenceActive[p]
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
        admissionFenceActive, deleteVerified, pvcPending,
        pvcCreatedWithoutActivePool, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

DeleteTenantPVC(p) ==
    /\ pvcBound[p] = TRUE
    /\ pvcBound' = [pvcBound EXCEPT ![p] = FALSE]
    /\ pvcCreatedWithoutActivePool' = [pvcCreatedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, deleteVerified, pvcPending, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Pillar 3 (Stage 2): HCI Node Free-Disk Expansion with Hardware-Unique ID & Live Pre-Apply Re-Verification ---

ProvisionDiskForLonghorn(slot, id) ==
    /\ (\A q \in Pools : gitPoolState[q] # "Draining")
    /\ LiveVerifyFreeDisk(slot, id)
    /\ ClaimedDisksFor("Longhorn") = {}
    /\ gitPoolState["longhorn-rwx"] \in {"Absent", "Active"}
    /\ ~admissionFenceActive["longhorn-rwx"]
    /\ (gitPoolState["longhorn-rwx"] = "Absent" =>
            (~pvcPending["longhorn-rwx"] /\ ~pvcBound["longhorn-rwx"]))
    /\ cachedSlotDisk' = [cachedSlotDisk EXCEPT ![slot] = liveSlotDisk[slot]]
    /\ gitDiskClaim' = [gitDiskClaim EXCEPT ![id] = "Longhorn"]
    /\ gitDiskSelector' = [gitDiskSelector EXCEPT ![id] = "HwById"]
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
        gitDefaultPool, liveDefaultPools, admissionFenceActive, deleteVerified,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cephClusterApplied, cephClusterDevices,
        cephReplicaSize
       >>

\* Guided Talos mount execution & live ProbeNodeDisks verification:
\* Evaluates the emitted Talos UserVolumeConfig diskSelector via ResolveClaimTarget(gitDiskSelector[id], ...):
\* - With "HwById" (disk.wwid / disk.serial + disk.size, NEVER disk.bus_path or disk.dev_path),
\*   a post-claim same-slot, same-size swap ("id_d1" -> "id_foreign") resolves to {}, leaving
\*   "id_foreign" completely unformatted and transitioning the claim safely to "Degraded".
CompleteGuidedTalosMount(slot, id) ==
    /\ gitDiskClaim[id] = "Longhorn"
    /\ diskClaimPhase[id] = "AwaitingTalosMount"
    /\ slot = ClaimRecordedSlot(id)
    /\ probeOnline = TRUE
    /\ LET matched == ResolveClaimTarget(gitDiskSelector[id], slot, id, DiskSize(id))
           mountable == {d \in matched : physDiskState[d] \in {"Raw", "ForeignData", "RawNoStableId"}}
       IN
       /\ cachedSlotDisk' = [cachedSlotDisk EXCEPT ![slot] = liveSlotDisk[slot]]
       /\ physDiskState' = [d \in PhysDisks |->
            IF d \in mountable THEN "FormattedMounted" ELSE physDiskState[d]]
       /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] =
            IF id \in mountable /\ HasUniqueHwId(id) THEN "Provisioning" ELSE "Degraded"]
       /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        admissionFenceActive, deleteVerified, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, gitDiskClaim, gitDiskSelector, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced
       >>

ProvisionDiskForRookCeph(slot, id) ==
    /\ (\A q \in Pools : gitPoolState[q] # "Draining")
    /\ LiveVerifyFreeDisk(slot, id)
    /\ ClaimedDisksFor("RookCeph") = {}
    /\ gitPoolState["ceph-rbd"] \in {"Absent", "Active"}
    /\ ~admissionFenceActive["ceph-rbd"]
    /\ (gitPoolState["ceph-rbd"] = "Absent" =>
            (~pvcPending["ceph-rbd"] /\ ~pvcBound["ceph-rbd"]))
    /\ cachedSlotDisk' = [cachedSlotDisk EXCEPT ![slot] = liveSlotDisk[slot]]
    /\ gitDiskClaim' = [gitDiskClaim EXCEPT ![id] = "RookCeph"]
    /\ gitDiskSelector' = [gitDiskSelector EXCEPT ![id] = "HwById"]
    /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![id] = "Provisioning"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["rook-ceph"] = TRUE]
    /\ gitPoolState' = [gitPoolState EXCEPT !["ceph-rbd"] = "Active"]
    /\ infraSynced' = FALSE
    /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, admissionFenceActive, deleteVerified,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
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
    \/ \E p \in Pools : ActivatePvcAdmissionFence(p)
    \/ \E p \in Pools : FenceLivePoolStorageClass(p)
    \/ \E p \in Pools : VerifyZeroPVCsBeforeCommit(p)
    \/ \E p \in Pools : CommitDeletePoolToGit(p)
    \/ \E p \in Pools : AbortDrainPool(p)
    \/ \E p \in Pools : SetDefaultStoragePool(p)
    \/ \E p \in Pools : StartArkAllocation(p)
    \/ \E p \in Pools : CompleteArkAllocation(p)
    \/ \E p \in Pools : CancelArkAllocation(p)
    \/ \E p \in Pools : CreateExternalPendingPVC(p)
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
    /\ admissionFenceActive \in [Pools -> BOOLEAN]
    /\ deleteVerified \in [Pools -> BOOLEAN]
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

\* r1 Finding #2a: Probe pod on node A can never overwrite node B's disk inventory report.
PerNodeProbeIsolation ==
    \A n \in Nodes : cachedReportAuthor[n] = n

\* r1 Finding #2b & r2 Finding #1: Swapped-in same-slot same-size foreign disks ("id_foreign")
\* and disks lacking unique hardware WWN/serial ("id_nostable", even with bus_path!) are NEVER claimed or wiped.
ForeignOrSwappedDiskNeverWiped ==
    /\ physDiskState["id_foreign"] = "ForeignData"
    /\ gitDiskClaim["id_foreign"] = "None"
    /\ diskClaimPhase["id_foreign"] = "Unclaimed"
    /\ "id_foreign" \notin cephClusterDevices
    /\ physDiskState["id_nostable"] = "RawNoStableId"
    /\ gitDiskClaim["id_nostable"] = "None"
    /\ diskClaimPhase["id_nostable"] = "Unclaimed"
    /\ "id_nostable" \notin cephClusterDevices

\* r2 Finding #1: bus_path / /dev/disk/by-path is strictly display-only; every disk claim and
\* runtime device target strictly uses "HwById" on a disk with HasUniqueHwId(id).
NoSlotPathSelectorClaim ==
    \A id \in PhysDisks :
        /\ gitDiskSelector[id] # "SlotByPath"
        /\ (gitDiskClaim[id] # "None" => (gitDiskSelector[id] = "HwById" /\ HasUniqueHwId(id)))
        /\ (gitDiskClaim[id] = "None" => gitDiskSelector[id] = "None")
        /\ (id \in cephClusterDevices => (gitDiskSelector[id] = "HwById" /\ HasUniqueHwId(id)))

\* Hardware Safety 1: OS disk (STATE/EPHEMERAL/boot) is NEVER selectable, mounted, formatted, or claimed.
OSDiskNeverClaimedOrMutated ==
    /\ liveSlotDisk["sda_os"] = "id_os"
    /\ LiveDiskClassification("id_os") = "OS_PROTECTED"
    /\ gitDiskClaim["id_os"] = "None"
    /\ gitDiskSelector["id_os"] = "None"
    /\ diskClaimPhase["id_os"] = "Unclaimed"
    /\ physDiskState["id_os"] = "OS"
    /\ "id_os" \notin cephClusterDevices

\* Hardware Safety 2: Mutual exclusion & unique hardware-ID requirement across Longhorn and Rook-Ceph claims.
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

\* Core Preservation: ark-state-git & ark-tls-ca PVCs and local-path backend/pool are never disrupted.
SystemPVCsAlwaysPreserved ==
    /\ sysPvcBound = TRUE
    /\ gitBackendEnabled["local-path"] = TRUE
    /\ liveBackendState["local-path"] = "Ready"
    /\ gitPoolState["local-path"] = "Active"
    /\ livePoolExists["local-path"] = TRUE
    /\ ~admissionFenceActive["local-path"]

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
        /\ \A p \in Pools : (gitPoolState[p] = "Tombstoned" => admissionFenceActive[p] = TRUE)
        /\ \A b \in Backends : (~gitBackendEnabled[b] => liveBackendState[b] = "Standby")

\* r2 Finding #2: Final 0-PVC verification before Git pool deletion is only valid while Draining
\* with BOTH the ValidatingAdmissionPolicy fence active AND live StorageClass fenced.
PoolDeleteVerifiedRequiresFence ==
    \A p \in Pools :
        deleteVerified[p] =>
            /\ gitPoolState[p] = "Draining"
            /\ admissionFenceActive[p] = TRUE
            /\ livePoolExists[p] = FALSE
            /\ inFlightAllocPool # p

\* r2 Finding #2:
\* (1) A Tombstoned pool permanently keeps its admission fence active, never exists as a live
\*     StorageClass, and NEVER has any Pending, Bound, or in-flight PVC.
\* (2) Any orphan Pending PVC submitted while a pool name was Absent (or Tombstoned under mutation)
\*     can NEVER be adopted or bound by a newly created/recreated pool.
NoPendingOrBoundPVCOnTombstonedPool ==
    \A p \in Pools :
        /\ ((gitPoolState[p] = "Tombstoned") =>
                /\ admissionFenceActive[p] = TRUE
                /\ livePoolExists[p] = FALSE
                /\ pvcPending[p] = FALSE
                /\ pvcBound[p] = FALSE
                /\ inFlightAllocPool # p)
        /\ (pvcCreatedWithoutActivePool[p] =>
                /\ gitPoolState[p] = "Absent"
                /\ pvcBound[p] = FALSE)

\* r1 Finding #1 & r2 Finding #2: No pool with Bound PVCs, Pending PVCs, or in-flight allocations
\* is ever deleted (Tombstoned), and its CSI backend is never disabled while the pool exists.
ActivePVCsBlockDeleteAndSuspend ==
    \A p \in Pools :
        /\ ((pvcBound[p] \/ inFlightAllocPool = p) =>
                /\ GitPoolPresent(p)
                /\ gitBackendEnabled[PoolBackend(p)] = TRUE)
        /\ (pvcPending[p] =>
                /\ gitPoolState[p] # "Tombstoned"
                /\ (GitPoolPresent(p) => gitBackendEnabled[PoolBackend(p)] = TRUE))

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
