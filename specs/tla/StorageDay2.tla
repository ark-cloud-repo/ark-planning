---- MODULE StorageDay2 ----
EXTENDS Naturals, FiniteSets

VARIABLES
    singleNodeCluster,
    talosApiConfigured,
    sysPvcBound,
    localPathCustomDir,
    liveLocalPathCustomDir,
    gitBackendEnabled,
    liveBackendState,
    crdInstalled,
    gitPoolExists,
    livePoolExists,
    gitDefaultPool,
    liveDefaultPools,
    pvcBound,
    gitDiskClaim,
    diskClaimPhase,
    hostDiskState,
    cephClusterApplied,
    cephClusterDevices,
    cephReplicaSize,
    infraSynced,
    clustersSynced

vars == <<
    singleNodeCluster,
    talosApiConfigured,
    sysPvcBound,
    localPathCustomDir,
    liveLocalPathCustomDir,
    gitBackendEnabled,
    liveBackendState,
    crdInstalled,
    gitPoolExists,
    livePoolExists,
    gitDefaultPool,
    liveDefaultPools,
    pvcBound,
    gitDiskClaim,
    diskClaimPhase,
    hostDiskState,
    cephClusterApplied,
    cephClusterDevices,
    cephReplicaSize,
    infraSynced,
    clustersSynced
>>

Backends == {"local-path", "nfs", "longhorn", "rook-ceph"}
Pools == {"local-path", "nfs-nas", "longhorn-rwx", "ceph-rbd"}
Disks == {"sda_os", "sdb", "sdc"}

BackendStates == {"Standby", "Activating", "Ready", "Degraded"}
DiskClaims == {"None", "Longhorn", "RookCeph"}
ClaimPhases == {"Unclaimed", "AwaitingTalosMount", "Provisioning", "Ready"}
HostDiskStates == {"OS", "Raw", "FormattedMounted", "CephBlueStore"}

IsOSDisk(d) == (d = "sda_os")

PoolBackend(p) ==
    CASE p = "local-path" -> "local-path"
      [] p = "nfs-nas" -> "nfs"
      [] p = "longhorn-rwx" -> "longhorn"
      [] p = "ceph-rbd" -> "rook-ceph"

DiskClassification(d) ==
    IF IsOSDisk(d) \/ hostDiskState[d] = "OS" THEN "OS_PROTECTED"
    ELSE IF hostDiskState[d] = "FormattedMounted" /\ gitDiskClaim[d] = "Longhorn" THEN "MOUNTED_ARK"
    ELSE IF hostDiskState[d] = "CephBlueStore" \/ gitDiskClaim[d] # "None" THEN "IN_USE"
    ELSE "FREE_RAW"

ClaimedDisksFor(claimKind) ==
    {d \in Disks : gitDiskClaim[d] = claimKind}

ReadyLonghornDisks ==
    {d \in Disks : gitDiskClaim[d] = "Longhorn" /\ hostDiskState[d] = "FormattedMounted"}

Init ==
    /\ singleNodeCluster \in BOOLEAN
    /\ talosApiConfigured \in BOOLEAN
    /\ sysPvcBound = TRUE
    /\ localPathCustomDir = FALSE
    /\ liveLocalPathCustomDir = FALSE
    /\ gitBackendEnabled = [b \in Backends |-> b = "local-path"]
    /\ liveBackendState = [b \in Backends |-> IF b = "local-path" THEN "Ready" ELSE "Standby"]
    /\ crdInstalled = [b \in Backends |-> b \in {"local-path", "nfs"}]
    /\ gitPoolExists = [p \in Pools |-> p = "local-path"]
    /\ livePoolExists = [p \in Pools |-> p = "local-path"]
    /\ gitDefaultPool = "local-path"
    /\ liveDefaultPools = {"local-path"}
    /\ pvcBound = [p \in Pools |-> FALSE]
    /\ gitDiskClaim = [d \in Disks |-> "None"]
    /\ diskClaimPhase = [d \in Disks |-> "Unclaimed"]
    /\ hostDiskState = [d \in Disks |-> IF IsOSDisk(d) THEN "OS" ELSE "Raw"]
    /\ cephClusterApplied = FALSE
    /\ cephClusterDevices = {}
    /\ cephReplicaSize = 0
    /\ infraSynced = TRUE
    /\ clustersSynced = TRUE

\* --- Stage 1 Periodic Flux Bootstrap Resync (ark-stage-1-csi-git) ---
\* Because StorageClass/local-path and ConfigMap/local-path-config carry
\* kustomize.toolkit.fluxcd.io/ssa: IfNotPresent + prune: disabled, and the 4 standby
\* HelmReleases are moved exclusively into state.git (./storage/infra), Stage 1 resync
\* creates local-path only if missing and NEVER overwrites Day-2 changes.
ReconcileStage1Bootstrap ==
    /\ livePoolExists' = [livePoolExists EXCEPT !["local-path"] = TRUE]
    /\ liveDefaultPools' =
        IF livePoolExists["local-path"]
        THEN liveDefaultPools
        ELSE liveDefaultPools \cup {"local-path"}
    /\ liveLocalPathCustomDir' =
        IF livePoolExists["local-path"]
        THEN liveLocalPathCustomDir
        ELSE FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        gitBackendEnabled, liveBackendState, crdInstalled, gitPoolExists,
        gitDefaultPool, pvcBound, gitDiskClaim, diskClaimPhase, hostDiskState,
        cephClusterApplied, cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Flux Day-2 Kustomization 1: ark-storage-infra (./storage/infra) ---
\* Applies built-in K8s & Flux resources: HelmReleases, local-path-config, StorageClasses.
\* Never deadlocks on missing Rook/Longhorn CRDs because CRs live in ./storage/clusters!
ReconcileStorageInfra ==
    /\ liveLocalPathCustomDir' = localPathCustomDir
    /\ livePoolExists' = gitPoolExists
    /\ liveDefaultPools' = {gitDefaultPool}
    /\ liveBackendState' = [b \in Backends |->
        IF b = "local-path" THEN "Ready"
        ELSE IF ~gitBackendEnabled[b] THEN "Standby"
        ELSE IF liveBackendState[b] = "Standby" THEN "Activating"
        ELSE liveBackendState[b]]
    /\ infraSynced' = TRUE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        gitBackendEnabled, crdInstalled, gitPoolExists, gitDefaultPool, pvcBound,
        gitDiskClaim, diskClaimPhase, hostDiskState, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, clustersSynced
       >>

\* Flux helm-controller finishes installing/activating an enabled CSI HelmRelease
\* and registers its CRDs (Longhorn nodes.longhorn.io / Rook ceph.rook.io/v1).
CompleteBackendActivation(b) ==
    /\ b # "local-path"
    /\ gitBackendEnabled[b] = TRUE
    /\ liveBackendState[b] \in {"Activating", "Degraded"}
    /\ liveBackendState' = [liveBackendState EXCEPT ![b] = "Ready"]
    /\ crdInstalled' = [crdInstalled EXCEPT ![b] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, gitBackendEnabled, gitPoolExists, livePoolExists,
        gitDefaultPool, liveDefaultPools, pvcBound, gitDiskClaim, diskClaimPhase,
        hostDiskState, cephClusterApplied, cephClusterDevices, cephReplicaSize,
        infraSynced, clustersSynced
       >>

BackendDegrade(b) ==
    /\ b # "local-path"
    /\ gitBackendEnabled[b] = TRUE
    /\ liveBackendState[b] \in {"Activating", "Ready"}
    /\ liveBackendState' = [liveBackendState EXCEPT ![b] = "Degraded"]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, gitBackendEnabled, crdInstalled, gitPoolExists,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound, gitDiskClaim,
        diskClaimPhase, hostDiskState, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Flux Day-2 Kustomization 2: ark-storage-clusters (./storage/clusters) ---
\* Applies CephCluster + CephBlockPool + Longhorn node disk specs ONLY after CRDs exist.
ReconcileStorageClusters ==
    /\ (\A b \in {"longhorn", "rook-ceph"} :
            (ClaimedDisksFor(IF b = "longhorn" THEN "Longhorn" ELSE "RookCeph") # {}) =>
                crdInstalled[b] = TRUE)
    /\ LET cephDisks == ClaimedDisksFor("RookCeph") IN
       /\ IF cephDisks # {}
          THEN /\ crdInstalled["rook-ceph"] = TRUE
               /\ liveBackendState["rook-ceph"] = "Ready"
               /\ cephClusterApplied' = TRUE
               /\ cephClusterDevices' = cephDisks
               /\ cephReplicaSize' = IF singleNodeCluster THEN 1 ELSE 3
               /\ hostDiskState' = [d \in Disks |->
                    IF d \in cephDisks THEN "CephBlueStore" ELSE hostDiskState[d]]
          ELSE /\ UNCHANGED <<cephClusterApplied, cephClusterDevices, cephReplicaSize, hostDiskState>>
       /\ diskClaimPhase' = [d \in Disks |->
            IF gitDiskClaim[d] = "RookCeph" /\ cephDisks # {} /\ liveBackendState["rook-ceph"] = "Ready"
            THEN "Ready"
            ELSE IF gitDiskClaim[d] = "Longhorn" /\ hostDiskState[d] = "FormattedMounted" /\ liveBackendState["longhorn"] = "Ready"
            THEN "Ready"
            ELSE diskClaimPhase[d]]
    /\ clustersSynced' = TRUE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolExists, livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        gitDiskClaim, infraSynced
       >>

\* --- Pillar 2 (Stage 1): Day-2 Backend, Local-Path, External Pool, & Atomic Default Switch ---

EnableBackend(b) ==
    /\ b # "local-path"
    /\ gitBackendEnabled[b] = FALSE
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = TRUE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, liveBackendState, crdInstalled, gitPoolExists,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound, gitDiskClaim,
        diskClaimPhase, hostDiskState, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Safe Disable Guard: cannot disable local-path, cannot disable backend owning any pool
\* (or default pool / bound PVCs), and cannot disable HCI backend with claimed disks.
DisableBackend(b) ==
    /\ b # "local-path"
    /\ gitBackendEnabled[b] = TRUE
    /\ \A p \in Pools : PoolBackend(p) = b => (~gitPoolExists[p] /\ ~pvcBound[p] /\ gitDefaultPool # p)
    /\ (b = "longhorn" => ClaimedDisksFor("Longhorn") = {})
    /\ (b = "rook-ceph" => (ClaimedDisksFor("RookCeph") = {} /\ ~cephClusterApplied))
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT ![b] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, liveBackendState, crdInstalled, gitPoolExists,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound, gitDiskClaim,
        diskClaimPhase, hostDiskState, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

UpdateLocalPathDirs ==
    /\ localPathCustomDir = FALSE
    /\ localPathCustomDir' = TRUE
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, liveLocalPathCustomDir,
        gitBackendEnabled, liveBackendState, crdInstalled, gitPoolExists,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound, gitDiskClaim,
        diskClaimPhase, hostDiskState, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Create NFS external pool (auto-enables nfs backend atomically in state.git)
CreateNfsPool ==
    /\ gitPoolExists["nfs-nas"] = FALSE
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["nfs"] = TRUE]
    /\ gitPoolExists' = [gitPoolExists EXCEPT !["nfs-nas"] = TRUE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, pvcBound, gitDiskClaim, diskClaimPhase,
        hostDiskState, cephClusterApplied, cephClusterDevices, cephReplicaSize,
        clustersSynced
       >>

\* Safe Delete Pool Guard: never local-path, never current default pool, never with bound PVCs.
DeletePool(p) ==
    /\ p # "local-path"
    /\ gitPoolExists[p] = TRUE
    /\ gitDefaultPool # p
    /\ pvcBound[p] = FALSE
    /\ gitPoolExists' = [gitPoolExists EXCEPT ![p] = FALSE]
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, gitBackendEnabled, liveBackendState, crdInstalled,
        livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound, gitDiskClaim,
        diskClaimPhase, hostDiskState, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

\* Atomic Default StorageClass Switch under Git Lease:
\* Requires target pool to exist, be live in cluster, and its CSI backend to be Ready
\* (and for HCI pools, at least one Ready backing disk/cluster).
SetDefaultStoragePool(p) ==
    /\ gitPoolExists[p] = TRUE
    /\ livePoolExists[p] = TRUE
    /\ gitDefaultPool # p
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ gitDefaultPool' = p
    /\ infraSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolExists, livePoolExists, liveDefaultPools, pvcBound, gitDiskClaim,
        diskClaimPhase, hostDiskState, cephClusterApplied, cephClusterDevices,
        cephReplicaSize, clustersSynced
       >>

BindTenantPVC(p) ==
    /\ gitPoolExists[p] = TRUE
    /\ livePoolExists[p] = TRUE
    /\ liveBackendState[PoolBackend(p)] = "Ready"
    /\ (p = "longhorn-rwx" => ReadyLonghornDisks # {})
    /\ (p = "ceph-rbd" => cephClusterApplied = TRUE)
    /\ pvcBound[p] = FALSE
    /\ pvcBound' = [pvcBound EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolExists, livePoolExists, gitDefaultPool, liveDefaultPools,
        gitDiskClaim, diskClaimPhase, hostDiskState, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

DeleteTenantPVC(p) ==
    /\ pvcBound[p] = TRUE
    /\ pvcBound' = [pvcBound EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolExists, livePoolExists, gitDefaultPool, liveDefaultPools,
        gitDiskClaim, diskClaimPhase, hostDiskState, cephClusterApplied,
        cephClusterDevices, cephReplicaSize, infraSynced, clustersSynced
       >>

\* --- Pillar 3 (Stage 2): HCI Node Free-Disk Expansion (Longhorn & Rook-Ceph) ---

\* Claim FREE_RAW disk for Longhorn (or Local):
\* If Talos API is configured in-cluster, formats & mounts /var/mnt/ark-<disk> live (no-reboot);
\* otherwise enters AwaitingTalosMount until guided talosctl patch completes.
ProvisionDiskForLonghorn(d) ==
    /\ DiskClassification(d) = "FREE_RAW"
    /\ ~IsOSDisk(d)
    /\ gitDiskClaim[d] = "None"
    /\ hostDiskState[d] = "Raw"
    /\ gitDiskClaim' = [gitDiskClaim EXCEPT ![d] = "Longhorn"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["longhorn"] = TRUE]
    /\ gitPoolExists' = [gitPoolExists EXCEPT !["longhorn-rwx"] = TRUE]
    /\ IF talosApiConfigured
       THEN /\ hostDiskState' = [hostDiskState EXCEPT ![d] = "FormattedMounted"]
            /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![d] = "Provisioning"]
       ELSE /\ UNCHANGED hostDiskState
            /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![d] = "AwaitingTalosMount"]
    /\ infraSynced' = FALSE
    /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, pvcBound, cephClusterApplied,
        cephClusterDevices, cephReplicaSize
       >>

\* Guided fallback completion: operator runs `talosctl patch mc --mode=no-reboot`
\* and ark-disk-probe observes /var/mnt/ark-<disk> mounted -> auto-resumes Longhorn registration.
CompleteGuidedTalosMount(d) ==
    /\ gitDiskClaim[d] = "Longhorn"
    /\ diskClaimPhase[d] = "AwaitingTalosMount"
    /\ ~IsOSDisk(d)
    /\ hostDiskState[d] = "Raw"
    /\ hostDiskState' = [hostDiskState EXCEPT ![d] = "FormattedMounted"]
    /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![d] = "Provisioning"]
    /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, gitBackendEnabled, liveBackendState, crdInstalled,
        gitPoolExists, livePoolExists, gitDefaultPool, liveDefaultPools, pvcBound,
        gitDiskClaim, cephClusterApplied, cephClusterDevices, cephReplicaSize,
        infraSynced
       >>

\* Claim FREE_RAW disk for Rook-Ceph OSD:
\* Disk MUST remain unformatted raw (no Talos mount!). Commits rook-ceph activation,
\* CephCluster (useAllDevices: false, explicit device list), CephBlockPool, and StorageClass.
ProvisionDiskForRookCeph(d) ==
    /\ DiskClassification(d) = "FREE_RAW"
    /\ ~IsOSDisk(d)
    /\ gitDiskClaim[d] = "None"
    /\ hostDiskState[d] = "Raw"
    /\ gitDiskClaim' = [gitDiskClaim EXCEPT ![d] = "RookCeph"]
    /\ diskClaimPhase' = [diskClaimPhase EXCEPT ![d] = "Provisioning"]
    /\ gitBackendEnabled' = [gitBackendEnabled EXCEPT !["rook-ceph"] = TRUE]
    /\ gitPoolExists' = [gitPoolExists EXCEPT !["ceph-rbd"] = TRUE]
    /\ infraSynced' = FALSE
    /\ clustersSynced' = FALSE
    /\ UNCHANGED <<
        singleNodeCluster, talosApiConfigured, sysPvcBound, localPathCustomDir,
        liveLocalPathCustomDir, liveBackendState, crdInstalled, livePoolExists,
        gitDefaultPool, liveDefaultPools, pvcBound, hostDiskState,
        cephClusterApplied, cephClusterDevices, cephReplicaSize
       >>

Next ==
    \/ ReconcileStage1Bootstrap
    \/ ReconcileStorageInfra
    \/ \E b \in Backends : CompleteBackendActivation(b)
    \/ \E b \in Backends : BackendDegrade(b)
    \/ ReconcileStorageClusters
    \/ \E b \in Backends : EnableBackend(b)
    \/ \E b \in Backends : DisableBackend(b)
    \/ UpdateLocalPathDirs
    \/ CreateNfsPool
    \/ \E p \in Pools : DeletePool(p)
    \/ \E p \in Pools : SetDefaultStoragePool(p)
    \/ \E p \in Pools : BindTenantPVC(p)
    \/ \E p \in Pools : DeleteTenantPVC(p)
    \/ \E d \in Disks : ProvisionDiskForLonghorn(d)
    \/ \E d \in Disks : CompleteGuidedTalosMount(d)
    \/ \E d \in Disks : ProvisionDiskForRookCeph(d)

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---

TypeOK ==
    /\ singleNodeCluster \in BOOLEAN
    /\ talosApiConfigured \in BOOLEAN
    /\ sysPvcBound \in BOOLEAN
    /\ localPathCustomDir \in BOOLEAN
    /\ liveLocalPathCustomDir \in BOOLEAN
    /\ gitBackendEnabled \in [Backends -> BOOLEAN]
    /\ liveBackendState \in [Backends -> BackendStates]
    /\ crdInstalled \in [Backends -> BOOLEAN]
    /\ gitPoolExists \in [Pools -> BOOLEAN]
    /\ livePoolExists \in [Pools -> BOOLEAN]
    /\ gitDefaultPool \in Pools
    /\ liveDefaultPools \subseteq Pools
    /\ pvcBound \in [Pools -> BOOLEAN]
    /\ gitDiskClaim \in [Disks -> DiskClaims]
    /\ diskClaimPhase \in [Disks -> ClaimPhases]
    /\ hostDiskState \in [Disks -> HostDiskStates]
    /\ cephClusterApplied \in BOOLEAN
    /\ cephClusterDevices \subseteq Disks
    /\ cephReplicaSize \in {0, 1, 3}
    /\ infraSynced \in BOOLEAN
    /\ clustersSynced \in BOOLEAN

\* Hardware Safety 1: OS disk (STATE/EPHEMERAL/boot) is NEVER selectable, mounted, formatted, or claimed by Ceph.
OSDiskNeverClaimedOrMutated ==
    /\ DiskClassification("sda_os") = "OS_PROTECTED"
    /\ gitDiskClaim["sda_os"] = "None"
    /\ diskClaimPhase["sda_os"] = "Unclaimed"
    /\ hostDiskState["sda_os"] = "OS"
    /\ "sda_os" \notin cephClusterDevices

\* Hardware Safety 2: Mutual exclusion between Local/Longhorn formatted mounts and Rook-Ceph raw OSD claims.
DiskMutualExclusion ==
    \A d \in Disks :
        /\ (gitDiskClaim[d] = "Longhorn" => (d \notin cephClusterDevices /\ hostDiskState[d] \in {"Raw", "FormattedMounted"}))
        /\ (gitDiskClaim[d] = "RookCeph" => hostDiskState[d] \in {"Raw", "CephBlueStore"})
        /\ (d \in cephClusterDevices => (gitDiskClaim[d] = "RookCeph" /\ ~IsOSDisk(d) /\ hostDiskState[d] = "CephBlueStore"))
        /\ (hostDiskState[d] = "FormattedMounted" => (gitDiskClaim[d] = "Longhorn" /\ ~IsOSDisk(d)))

\* Core Preservation: ark-state-git & ark-tls-ca PVCs and local-path backend/pool are never disrupted.
SystemPVCsAlwaysPreserved ==
    /\ sysPvcBound = TRUE
    /\ gitBackendEnabled["local-path"] = TRUE
    /\ liveBackendState["local-path"] = "Ready"
    /\ gitPoolExists["local-path"] = TRUE
    /\ livePoolExists["local-path"] = TRUE

\* Default StorageClass Atomicity: never 0 defaults and never 2 competing defaults!
ExactlyOneDefaultPool ==
    /\ gitPoolExists[gitDefaultPool] = TRUE
    /\ Cardinality(liveDefaultPools) = 1
    /\ \A p \in liveDefaultPools : livePoolExists[p] = TRUE

\* Flux Ownership Isolation: once ark-storage-infra syncs, periodic Stage 1 resyncs NEVER revert Day-2 state.
Stage1NeverRevertsDay2 ==
    infraSynced =>
        /\ liveDefaultPools = {gitDefaultPool}
        /\ livePoolExists = gitPoolExists
        /\ liveLocalPathCustomDir = localPathCustomDir
        /\ \A b \in Backends : (~gitBackendEnabled[b] => liveBackendState[b] = "Standby")

\* Active PVC Guard: no pool with bound PVCs is deleted and its CSI backend is never disabled.
ActivePVCsBlockDeleteAndSuspend ==
    \A p \in Pools :
        pvcBound[p] =>
            /\ gitPoolExists[p] = TRUE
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
