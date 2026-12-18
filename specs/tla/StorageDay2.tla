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
    fenceState,
    createVerified,
    deleteVerified,
    pvcAdmittedInFlight,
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
FenceStates == {"None", "Partial", "AllEnforced", "Quiesced"}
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
FenceEnforcedEverywhere(p) == (fenceState[p] \in {"AllEnforced", "Quiesced"})
FenceQuiesced(p) == (fenceState[p] = "Quiesced")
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
    /\ (\A q \in Pools : ~pvcBound[q] /\ ~pvcPending[q] /\ ~pvcAdmittedInFlight[q])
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
    /\ fenceState = [p \in Pools |-> "None"]
    /\ createVerified = [p \in Pools |-> FALSE]
    /\ deleteVerified = [p \in Pools |-> FALSE]
    /\ pvcAdmittedInFlight = [p \in Pools |-> FALSE]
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

\* --- Per-Node Probe Auth, Availability, & Same-Slot Same-Size Hot-Swap (r1 #2, r2 #1) ---

\* NodeDiskProbeService.ReportNodeDisks: authenticated via K8s TokenReview
\* (aud: ark-disk-probe) + Pod-to-Node binding (pod.Spec.NodeName == req.NodeName).
ReportNodeDisks(podNode, targetNode) ==
    /\ podNode \in Nodes
    /\ targetNode \in Nodes
    /\ podNode = targetNode
    /\ (\A q \in Pools : gitPoolState[q] \notin {"Creating", "Draining"})
    /\ (targetNode = "n1" => probeOnline = TRUE)
    /\ cachedReportAuthor' = [cachedReportAuthor EXCEPT ![targetNode] = podNode]
    /\ cachedSlotDisk' =
        IF targetNode = "n1" /\ (\A b \in Backends \ {"local-path"} : ~gitBackendEnabled[b])
        THEN liveSlotDisk
        ELSE cachedSlotDisk
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, sysPvcBound,
        gitBackendEnabled, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, physDiskState,
        gitDiskClaim, gitDiskSelector, diskClaimPhase, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

SetProbeOnline(online) ==
    /\ online \in BOOLEAN
    /\ probeOnline # online
    /\ (~online =>
            /\ infraSynced
            /\ gitPoolState["nfs-nas"] = "Absent"
            /\ NoActiveOrInFlightPVC
            /\ (physDiskState["id_d1"] = "Raw" \/ physDiskState["id_d2"] = "Raw"))
    /\ probeOnline' = online
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, cachedReportAuthor, sysPvcBound,
        gitBackendEnabled, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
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
    /\ (\A q \in Pools : gitPoolState[q] \notin {"Creating", "Draining"})
    /\ physDiskState["id_d2"] = "Raw"
    /\ liveSlotDisk["sdb"] # newId
    /\ DiskSize(liveSlotDisk["sdb"]) = DiskSize(newId)
    /\ physDiskState[liveSlotDisk["sdb"]] \in {"Raw", "ForeignData", "RawNoStableId"}
    /\ liveSlotDisk' = [liveSlotDisk EXCEPT !["sdb"] = newId]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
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
        gitPoolState, gitDefaultPool, fenceState, createVerified,
        deleteVerified, pvcAdmittedInFlight, admittedWithoutActivePool,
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, gitDefaultPool, fenceState, createVerified,
        deleteVerified, pvcAdmittedInFlight, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Flux completes/retries applying remaining ./storage/infra objects (including ./storage/infra/tombstones).
\* - Pools in "Creating" have not been committed to Git yet; their temporary VAP/Binding carries
\*   prune: disabled so Flux leaves both livePoolExists[p]=FALSE and fenceState[p] untouched.
\* - Pools in "Active" receive live StorageClass/<pool>, while any temporary create-reservation fence
\*   (prune: disabled) stays active until ReleaseCreateFenceAfterLiveSC explicitly removes it.
\* - Pools in "Draining" carry ssa: Ignore so Flux preserves their live StorageClass fence.
\* - Pools in "Tombstoned" persist ValidatingAdmissionPolicy/ark-pvc-fence-<pool> permanently!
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, crdInstalled, gitPoolState,
        gitDefaultPool, fenceState, createVerified, deleteVerified,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

CompleteBackendActivation(b) ==
    /\ b # "local-path"
    /\ (\A q \in Pools : ~(gitPoolState[q] = "Active" /\ FenceInstalled(q)))
    /\ gitBackendEnabled[b] = TRUE
    /\ liveBackendState[b] \in {"Activating", "Degraded"}
    /\ liveBackendState' = [liveBackendState EXCEPT ![b] = "Ready"]
    /\ crdInstalled' = [crdInstalled EXCEPT ![b] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, gitPoolState, livePoolExists,
        gitDefaultPool, liveDefaultPools, fenceState, createVerified,
        deleteVerified, pvcAdmittedInFlight, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

BackendDegrade(b) ==
    /\ b # "local-path"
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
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
    /\ (\A q \in Pools : ~(gitPoolState[q] = "Active" /\ FenceInstalled(q)))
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
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        gitDiskClaim, gitDiskSelector, infraSynced
       >>

\* --- Pillar 2 (Stage 1): Backends, Pre-Fenced Pool Creation, Multi-APIServer Quiesced Drain + Tombstone ---

EnableBackend(b) ==
    /\ b = "nfs"
    /\ NoAdminLifecycleInProgress
    /\ gitBackendEnabled[b] = FALSE
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = TRUE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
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
         /\ inFlightAllocPool # p
         /\ gitDefaultPool # p)
    /\ (b = "longhorn" => ClaimedDisksFor("Longhorn") = {})
    /\ (b = "rook-ceph" => (ClaimedDisksFor("RookCeph") = {} /\ ~cephClusterApplied))
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, gitPoolState,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* --- Multi-APIServer Admission Fence Propagation & Request-Timeout Quiescence Barrier (r3 #1 & #2) ---

\* Step 1 of Fence Activation: ValidatingAdmissionPolicy + Binding (ark-pvc-fence-<pool>,
\* failurePolicy: Fail) is created in etcd and begins propagating across kube-apiserver replicas.
\* While in "Partial", lagging kube-apiserver replicas have NOT yet compiled/enforced the policy!
PropagateFencePartial(p) ==
    /\ gitPoolState[p] \in {"Creating", "Draining"}
    /\ fenceState[p] = "None"
    /\ fenceState' = [fenceState EXCEPT ![p] = "Partial"]
    /\ createVerified' = [createVerified EXCEPT ![p] = FALSE]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Step 2 of Fence Activation: ark-control-plane enumerates ALL control-plane kube-apiserver
\* endpoints (EndpointSlice default/kubernetes cross-checked against Ready control-plane Nodes)
\* and verifies EVERY kube-apiserver endpoint individually rejects the DryRun:["All"] PVC CREATE
\* probe in ark-images with Forbidden citing ark-pvc-fence-<pool> ("AllEnforced").
\* From this instant, NO new external PVC request can pass admission on ANY kube-apiserver,
\* though pre-fence admitted in-flight requests may still be completing their etcd write!
ConfirmAllApiServersEnforced(p) ==
    /\ gitPoolState[p] \in {"Creating", "Draining"}
    /\ fenceState[p] = "Partial"
    /\ fenceState' = [fenceState EXCEPT ![p] = "AllEnforced"]
    /\ createVerified' = [createVerified EXCEPT ![p] = FALSE]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Step 3 of Fence Activation (Quiescence Barrier): ark-control-plane verifies a bounded
\* kube-apiserver --request-timeout across all kube-system kube-apiserver pods and waits
\* max_request_timeout + clock_skew_margin AFTER AllEnforced, guaranteeing that every
\* pre-fence admitted in-flight PVC write has strictly either persisted to etcd or failed/timed out
\* (~pvcAdmittedInFlight[p]) before transitioning to "Quiesced".
WaitFenceQuiescenceBarrier(p) ==
    /\ gitPoolState[p] \in {"Creating", "Draining"}
    /\ fenceState[p] = "AllEnforced"
    /\ ~pvcAdmittedInFlight[p]
    /\ fenceState' = [fenceState EXCEPT ![p] = "Quiesced"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* --- Pre-Fenced New Pool Creation with Split Check/Create (r3 Finding #1) ---

\* Create Step (a) BeginCreateNfsPool (and BeginCreateHciPool for Stage 2 auto-created pools):
\* Rejects "Tombstoned" pool names (POOL_NAME_TOMBSTONED) and reserves brand-new ("Absent")
\* pool name in "Creating" BEFORE querying orphan PVCs so temporary VAP/Binding fence is installed first.
BeginCreateNfsPool ==
    /\ NoAdminLifecycleInProgress
    /\ gitPoolState["nfs-nas"] = "Absent"
    /\ fenceState["nfs-nas"] = "None"
    /\ ~livePoolExists["nfs-nas"]
    /\ gitPoolState' = [gitPoolState EXCEPT !["nfs-nas"] = "Creating"]
    /\ createVerified' = [createVerified EXCEPT !["nfs-nas"] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        deleteVerified, pvcAdmittedInFlight, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

BeginCreateHciPool(p) ==
    /\ p \in CreateableHciPools
    /\ NoAdminLifecycleInProgress
    /\ (\E s \in Slots, d \in PhysDisks : LiveVerifyFreeDisk(s, d))
    /\ gitPoolState[p] = "Absent"
    /\ fenceState[p] = "None"
    /\ ~livePoolExists[p]
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Creating"]
    /\ createVerified' = [createVerified EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        deleteVerified, pvcAdmittedInFlight, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Create Step (b) VerifyZeroOrphanPVCsForCreate (SEPARATE transition before Git create commit!):
\* Strictly gated on fenceState[p] = "Quiesced" (all kube-apiserver endpoints enforcing the
\* reservation fence AND all pre-fence admitted in-flight PVC writes drained). Executes non-cached
\* quorum List(PVC, ResourceVersion: "") across all namespaces confirming 0 orphan Pending/Bound PVCs.
VerifyZeroOrphanPVCsForCreate(p) ==
    /\ gitPoolState[p] = "Creating"
    /\ CreateFenceReadyForFinalCheck(p)
    /\ ~livePoolExists[p]
    /\ ~createVerified[p]
    /\ ~pvcPending[p]
    /\ ~pvcBound[p]
    /\ createVerified' = [createVerified EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Create Step (c1) CommitCreateNfsPoolToGit (SEPARATE transition after VerifyZeroOrphanPVCsForCreate!):
\* Commits storage/infra/pools/nfs-nas.yaml ("Active") while KEEPING the temporary admission fence
\* active until Flux reconciles and creates live StorageClass/nfs-nas.
CommitCreateNfsPoolToGit ==
    /\ gitPoolState["nfs-nas"] = "Creating"
    /\ createVerified["nfs-nas"] = TRUE
    /\ FenceQuiesced("nfs-nas")
    /\ ~livePoolExists["nfs-nas"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["nfs"] = TRUE]
    /\ gitPoolState' = [gitPoolState EXCEPT !["nfs-nas"] = "Active"]
    /\ createVerified' = [createVerified EXCEPT !["nfs-nas"] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, fenceState, deleteVerified,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Create Step (c2) AbortCreateNfsPool / AbortCreateHciPool:
\* If any orphan Pending/Bound PVC exists OR multi-APIServer propagation / quiescence barrier
\* cannot be confirmed, removes the temporary VAP/Binding and restores pool state to "Absent".
AbortCreateNfsPool ==
    /\ gitPoolState["nfs-nas"] = "Creating"
    /\ (pvcPending["nfs-nas"] = TRUE \/ pvcBound["nfs-nas"] = TRUE \/ ~FenceQuiesced("nfs-nas"))
    /\ gitPoolState' = [gitPoolState EXCEPT !["nfs-nas"] = "Absent"]
    /\ fenceState' = [fenceState EXCEPT !["nfs-nas"] = "None"]
    /\ createVerified' = [createVerified EXCEPT !["nfs-nas"] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, deleteVerified,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

AbortCreateHciPool(p) ==
    /\ p \in CreateableHciPools
    /\ gitPoolState[p] = "Creating"
    /\ (pvcPending[p] = TRUE \/ pvcBound[p] = TRUE \/ ~FenceQuiesced(p))
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Absent"]
    /\ fenceState' = [fenceState EXCEPT ![p] = "None"]
    /\ createVerified' = [createVerified EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, deleteVerified,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Create Step (d) ReleaseCreateFenceAfterLiveSC:
\* Releases the temporary create-reservation ValidatingAdmissionPolicy + Binding ONLY AFTER
\* Flux has reconciled and created live StorageClass/<pool>.
ReleaseCreateFenceAfterLiveSC(p) ==
    /\ gitPoolState[p] = "Active"
    /\ livePoolExists[p] = TRUE
    /\ FenceInstalled(p)
    /\ fenceState' = [fenceState EXCEPT ![p] = "None"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* --- Multi-Stage Safe DeleteStoragePool (r1 #1, r2 #2, r3 #2 — Quiesced Multi-APIServer Fence + Tombstone) ---

\* Drain Step (a) BeginDrainPool: marks pool Draining (ssa: Ignore), blocking new Ark allocations.
\* Note: BeginDrainPool only observes persisted etcd PVCs (pvcBound/pvcPending) and in-flight Ark
\* allocations; an external PVC already admitted in kube-apiserver memory (pvcAdmittedInFlight[p]=TRUE)
\* is invisible to etcd List(PVC) until the quiescence barrier drains it!
BeginDrainPool(p) ==
    /\ p # "local-path"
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, pvcAdmittedInFlight, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Drain Step (c) FenceLivePoolStorageClass: after admission fence is quiesced across all API servers
\* and 0 in-flight Ark allocations remain, deletes live StorageClass/<pool> so persisted Pending PVCs cannot bind.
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, pvcAdmittedInFlight, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Drain Step (d) VerifyZeroPVCsBeforeCommit (SEPARATE transition before Git commit!):
\* Strictly gated on fenceState[p] = "Quiesced" (ALL kube-apiserver endpoints enforcing the fence
\* AND bounded request-timeout quiescence barrier elapsed so 0 pre-fence admitted writes remain in flight),
\* plus live StorageClass fenced, verifying 0 Bound, 0 Pending, and 0 in-flight allocations via quorum List.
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

\* Drain Step (e1) CommitDeletePoolToGit (SEPARATE transition after VerifyZeroPVCsBeforeCommit!):
\* Deletes storage/infra/pools/<pool>.yaml AND writes storage/infra/tombstones/<pool>.yaml
\* persisting ValidatingAdmissionPolicy/ark-pvc-fence-<pool> permanently ("Tombstoned").
CommitDeletePoolToGit(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ deleteVerified[p] = TRUE
    /\ FenceInstalled(p)
    /\ ~livePoolExists[p]
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Tombstoned"]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, fenceState,
        createVerified, pvcAdmittedInFlight, admittedWithoutActivePool,
        pvcPending, pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Drain Step (e2) AbortDrainPool: if any Bound, Pending, or in-flight PVC exists during Draining,
\* OR if multi-APIServer fence propagation / request-timeout quiescence verification fails,
\* removes the temporary admission fence and restores the pool to Active so Flux restores StorageClass.
AbortDrainPool(p) ==
    /\ gitPoolState[p] = "Draining"
    /\ (pvcBound[p] = TRUE \/ pvcPending[p] = TRUE \/ inFlightAllocPool = p \/ ~FenceQuiesced(p))
    /\ gitPoolState' = [gitPoolState EXCEPT ![p] = "Active"]
    /\ fenceState' = [fenceState EXCEPT ![p] = "None"]
    /\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, createVerified,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

SetDefaultStoragePool(p) ==
    /\ NoAdminLifecycleInProgress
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
        gitPoolState, livePoolExists, liveDefaultPools, fenceState,
        createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* Ark-managed allocation (CreateVolume / Golden DataVolume / VM boot disk):
\* Blocked when pool is Creating/Draining/Tombstoned or fenced; ALWAYS pins explicit storageClassName = p!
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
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
    /\ (\A q \in Pools : ~pvcBound[q] /\ ~pvcPending[q] /\ ~pvcAdmittedInFlight[q])
    /\ inFlightAllocPool' = "None"
    /\ arkAllocClass' = "None"
    /\ pvcBound' = [pvcBound EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

CancelArkAllocation(p) ==
    /\ inFlightAllocPool = p
    /\ inFlightAllocPool' = "None"
    /\ arkAllocClass' = "None"
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Separation of External PVC Admission Approval vs etcd Persistence (r3 Finding #2) ---

\* Stage 1 of External PVC Create: kube-apiserver admission decision.
\* Succeeds whenever NOT ALL kube-apiserver replicas enforce the ValidatingAdmissionPolicy fence yet
\* (fenceState[p] \in {"None", "Partial"}), regardless of whether StorageClass/p exists!
AdmitExternalPVC(p) ==
    /\ ExternalPvcRaceTarget(p)
    /\ ~FenceEnforcedEverywhere(p)
    /\ NoActiveOrInFlightPVC
    /\ (\A q \in Pools : PoolLifecycleBusy(q) => q = p)
    /\ pvcAdmittedInFlight' = [pvcAdmittedInFlight EXCEPT ![p] = TRUE]
    /\ admittedWithoutActivePool' = [admittedWithoutActivePool EXCEPT
        ![p] = (gitPoolState[p] \in {"Absent", "Creating", "Tombstoned"})]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Stage 2a of External PVC Create: already-admitted in-flight PVC finishes writing to etcd,
\* becoming visible to List(PVC) as Pending EVEN AFTER fenceState[p] reaches "AllEnforced"!
PersistAdmittedPVC(p) ==
    /\ pvcAdmittedInFlight[p] = TRUE
    /\ pvcAdmittedInFlight' = [pvcAdmittedInFlight EXCEPT ![p] = FALSE]
    /\ pvcPending' = [pvcPending EXCEPT ![p] = TRUE]
    /\ pvcCreatedWithoutActivePool' = [pvcCreatedWithoutActivePool EXCEPT
        ![p] = admittedWithoutActivePool[p]]
    /\ admittedWithoutActivePool' = [admittedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcBound, inFlightAllocPool,
        arkAllocClass, liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Stage 2b of External PVC Create: already-admitted in-flight PVC times out or fails etcd write
\* within kube-apiserver --request-timeout without persisting any object.
FailAdmittedPVC(p) ==
    /\ pvcAdmittedInFlight[p] = TRUE
    /\ pvcAdmittedInFlight' = [pvcAdmittedInFlight EXCEPT ![p] = FALSE]
    /\ admittedWithoutActivePool' = [admittedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Dynamic provisioning / binding of an already-persisted Pending PVC once live StorageClass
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
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcCreatedWithoutActivePool,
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
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* Out-of-band immediate PVC create + bind when live StorageClass and backend are Ready
\* and NOT all API servers enforce the admission fence yet:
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        inFlightAllocPool, arkAllocClass, liveSlotDisk, cachedSlotDisk,
        physDiskState, gitDiskClaim, gitDiskSelector, diskClaimPhase,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced,
        clustersSynced
       >>

DeleteTenantPVC(p) ==
    /\ pvcBound[p] = TRUE
    /\ pvcBound' = [pvcBound EXCEPT ![p] = FALSE]
    /\ pvcCreatedWithoutActivePool' = [pvcCreatedWithoutActivePool EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,
        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Pillar 3 (Stage 2): HCI Node Free-Disk Expansion with Hardware-Unique ID & Pre-Fenced Pool Create ---

ProvisionDiskForLonghorn(slot, id) ==
    /\ LiveVerifyFreeDisk(slot, id)
    /\ ClaimedDisksFor("Longhorn") = {}
    /\ \/ (NoAdminLifecycleInProgress /\ gitPoolState["longhorn-rwx"] = "Active" /\ ~FenceInstalled("longhorn-rwx"))
       \/ (gitPoolState["longhorn-rwx"] = "Creating"
           /\ createVerified["longhorn-rwx"] = TRUE
           /\ FenceQuiesced("longhorn-rwx")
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, fenceState, deleteVerified,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, cephClusterApplied, cephClusterDevices, cephReplicaSize
       >>

\* Guided Talos mount execution & live ProbeNodeDisks verification:
\* Evaluates the emitted Talos UserVolumeConfig diskSelector via ResolveClaimTarget(gitDiskSelector[id], ...):
\* - With "HwById" (disk.wwid / disk.serial + disk.size, NEVER disk.bus_path or disk.dev_path),
\*   a post-claim same-slot, same-size swap ("id_d1" -> "id_foreign") resolves to {}, leaving
\*   "id_foreign" completely unformatted and transitioning the claim safely to "Degraded".
CompleteGuidedTalosMount(slot, id) ==
    /\ (\A q \in Pools : ~(gitPoolState[q] = "Active" /\ FenceInstalled(q)))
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolState, livePoolExists, gitDefaultPool, liveDefaultPools,
        fenceState, createVerified, deleteVerified, pvcAdmittedInFlight,
        admittedWithoutActivePool, pvcPending, pvcCreatedWithoutActivePool,
        pvcBound, inFlightAllocPool, arkAllocClass, liveSlotDisk, gitDiskClaim,
        gitDiskSelector, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced
       >>

ProvisionDiskForRookCeph(slot, id) ==
    /\ LiveVerifyFreeDisk(slot, id)
    /\ ClaimedDisksFor("RookCeph") = {}
    /\ \/ (NoAdminLifecycleInProgress /\ gitPoolState["ceph-rbd"] = "Active" /\ ~FenceInstalled("ceph-rbd"))
       \/ (gitPoolState["ceph-rbd"] = "Creating"
           /\ createVerified["ceph-rbd"] = TRUE
           /\ FenceQuiesced("ceph-rbd")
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
        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,
        sysPvcBound, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, fenceState, deleteVerified,
        pvcAdmittedInFlight, admittedWithoutActivePool, pvcPending,
        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,
        liveSlotDisk, physDiskState, cephClusterApplied, cephClusterDevices,
        cephReplicaSize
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
    \/ \E p \in Pools : PropagateFencePartial(p)
    \/ \E p \in Pools : ConfirmAllApiServersEnforced(p)
    \/ \E p \in Pools : WaitFenceQuiescenceBarrier(p)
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
    \/ \E p \in Pools : AdmitExternalPVC(p)
    \/ \E p \in Pools : PersistAdmittedPVC(p)
    \/ \E p \in Pools : FailAdmittedPVC(p)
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
    /\ fenceState \in [Pools -> FenceStates]
    /\ createVerified \in [Pools -> BOOLEAN]
    /\ deleteVerified \in [Pools -> BOOLEAN]
    /\ pvcAdmittedInFlight \in [Pools -> BOOLEAN]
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
    /\ fenceState["local-path"] = "None"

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
        /\ \A p \in Pools : (gitPoolState[p] = "Tombstoned" => FenceInstalled(p))
        /\ \A b \in Backends : (~gitBackendEnabled[b] => liveBackendState[b] = "Standby")

\* r2 Finding #2: Final 0-PVC verification before Git pool deletion is only valid while Draining
\* with BOTH the ValidatingAdmissionPolicy fence installed AND live StorageClass fenced.
PoolDeleteVerifiedRequiresFence ==
    \A p \in Pools :
        deleteVerified[p] =>
            /\ gitPoolState[p] = "Draining"
            /\ FenceInstalled(p)
            /\ livePoolExists[p] = FALSE
            /\ inFlightAllocPool # p

\* r2 Finding #2 & r3 Findings #1 & #2:
\* (1) A Tombstoned pool permanently keeps its admission fence active, never exists as a live
\*     StorageClass, and NEVER has any Pending, Bound, or in-flight PVC.
\* (2) Any external PVC admitted or persisted while a pool name had no active pool ("Absent",
\*     "Creating", or "Tombstoned" under mutation) can NEVER be adopted or bound by an Active pool.
NoPendingOrBoundPVCOnTombstonedPool ==
    \A p \in Pools :
        /\ ((gitPoolState[p] = "Tombstoned") =>
                /\ FenceInstalled(p)
                /\ livePoolExists[p] = FALSE
                /\ pvcPending[p] = FALSE
                /\ pvcBound[p] = FALSE
                /\ inFlightAllocPool # p)
        /\ ((pvcCreatedWithoutActivePool[p] \/ admittedWithoutActivePool[p]) =>
                /\ gitPoolState[p] \in {"Absent", "Creating"}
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
