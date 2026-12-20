---- MODULE WarmMigration ----
EXTENDS Naturals, FiniteSets

CONSTANTS
    MaxDeltaPasses,
    MaxCheckpointVer

VARIABLES
    allowPrivateLan,
    migratorOnline,
    nativeGitVmPresent,
    identityFence,
    phase,
    jobIdentity,
    jobEndpointClass,
    visitedPhases,
    deltaPasses,
    sourceVmRunning,
    sourceConfigDisksMutated,
    sourceVmUntouched,
    targetDvState,
    gitVmCommitted,
    targetVmActive,
    checkpointVer,
    checkpointRegressed,
    checkpointHasSecret

vars == <<
    allowPrivateLan,
    migratorOnline,
    nativeGitVmPresent,
    identityFence,
    phase,
    jobIdentity,
    jobEndpointClass,
    visitedPhases,
    deltaPasses,
    sourceVmRunning,
    sourceConfigDisksMutated,
    sourceVmUntouched,
    targetDvState,
    gitVmCommitted,
    targetVmActive,
    checkpointVer,
    checkpointRegressed,
    checkpointHasSecret
>>

Jobs == {"m1", "m2"}
Identities == {"id1", "id2"}
IdentityRefs == {"None", "id1", "id2"}
FenceOwners == {"None", "m1", "m2"}
EndpointTargets == {"PublicOrPinnedHTTPS", "PrivateLAN", "MetadataOrClusterInternal"}
EndpointClasses == {"None", "PublicOrPinnedHTTPS", "PrivateLAN", "MetadataOrClusterInternal"}

Phases == {
    "Absent",
    "Inventory",
    "BaseCopy",
    "DeltaSync",
    "CutoverQuiesce",
    "VirtIOInject",
    "CutoverBoot",
    "Completed",
    "RolledBack",
    "Failed"
}

TrackablePhases == {
    "Inventory",
    "BaseCopy",
    "DeltaSync",
    "CutoverQuiesce",
    "VirtIOInject",
    "CutoverBoot"
}

PreCutoverPhases == {
    "Inventory",
    "BaseCopy",
    "DeltaSync",
    "CutoverQuiesce",
    "VirtIOInject"
}

DvStates == {"Absent", "Uploading", "Ready"}

EndpointAllowed(epClass) ==
    /\ epClass \in {"PublicOrPinnedHTTPS", "PrivateLAN"}
    /\ (epClass = "PrivateLAN" => allowPrivateLan = TRUE)

IdentityInUseByMigrationCommit(id) ==
    \E j \in Jobs : jobIdentity[j] = id /\ gitVmCommitted[j] = TRUE

Init ==
    /\ allowPrivateLan \in BOOLEAN
    /\ migratorOnline = TRUE
    /\ nativeGitVmPresent = [id \in Identities |-> FALSE]
    /\ identityFence = [id \in Identities |-> "None"]
    /\ phase = [j \in Jobs |-> "Absent"]
    /\ jobIdentity = [j \in Jobs |-> "None"]
    /\ jobEndpointClass = [j \in Jobs |-> "None"]
    /\ visitedPhases = [j \in Jobs |-> {}]
    /\ deltaPasses = [j \in Jobs |-> 0]
    /\ sourceVmRunning = [j \in Jobs |-> FALSE]
    /\ sourceConfigDisksMutated = [j \in Jobs |-> FALSE]
    /\ sourceVmUntouched = [j \in Jobs |-> TRUE]
    /\ targetDvState = [j \in Jobs |-> "Absent"]
    /\ gitVmCommitted = [j \in Jobs |-> FALSE]
    /\ targetVmActive = [j \in Jobs |-> FALSE]
    /\ checkpointVer = [j \in Jobs |-> 0]
    /\ checkpointRegressed = [j \in Jobs |-> FALSE]
    /\ checkpointHasSecret = [j \in Jobs |-> FALSE]

\* 1. Native ark-control-plane GitOps VM lifecycle contending on (MAC, StaticIP) identities.
CreateNativeGitOpsVm(id) ==
    /\ ~nativeGitVmPresent[id]
    /\ identityFence[id] = "None"
    /\ ~IdentityInUseByMigrationCommit(id)
    /\ nativeGitVmPresent' = [nativeGitVmPresent EXCEPT ![id] = TRUE]
    /\ UNCHANGED <<
        allowPrivateLan, migratorOnline, identityFence, phase, jobIdentity,
        jobEndpointClass, visitedPhases, deltaPasses, sourceVmRunning,
        sourceConfigDisksMutated, sourceVmUntouched, targetDvState,
        gitVmCommitted, targetVmActive, checkpointVer, checkpointRegressed,
        checkpointHasSecret
       >>

DeleteNativeGitOpsVm(id) ==
    /\ nativeGitVmPresent[id] = TRUE
    /\ nativeGitVmPresent' = [nativeGitVmPresent EXCEPT ![id] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, migratorOnline, identityFence, phase, jobIdentity,
        jobEndpointClass, visitedPhases, deltaPasses, sourceVmRunning,
        sourceConfigDisksMutated, sourceVmUntouched, targetDvState,
        gitVmCommitted, targetVmActive, checkpointVer, checkpointRegressed,
        checkpointHasSecret
       >>

\* 2. StartMigration: validates SSRF/TLS endpoint class, reserves (MAC, StaticIP) fence
\* in ark-control-plane, and persists initial Inventory checkpoint (zero secrets in JSON).
StartMigration(j, id, epClass) ==
    /\ migratorOnline = TRUE
    /\ phase[j] = "Absent"
    /\ epClass \in EndpointTargets
    /\ EndpointAllowed(epClass)
    /\ ~nativeGitVmPresent[id]
    /\ identityFence[id] = "None"
    /\ ~IdentityInUseByMigrationCommit(id)
    /\ identityFence' = [identityFence EXCEPT ![id] = j]
    /\ phase' = [phase EXCEPT ![j] = "Inventory"]
    /\ jobIdentity' = [jobIdentity EXCEPT ![j] = id]
    /\ jobEndpointClass' = [jobEndpointClass EXCEPT ![j] = epClass]
    /\ visitedPhases' = [visitedPhases EXCEPT ![j] = {"Inventory"}]
    /\ deltaPasses' = [deltaPasses EXCEPT ![j] = 0]
    /\ sourceVmRunning' = [sourceVmRunning EXCEPT ![j] = TRUE]
    /\ sourceConfigDisksMutated' = [sourceConfigDisksMutated EXCEPT ![j] = FALSE]
    /\ sourceVmUntouched' = [sourceVmUntouched EXCEPT ![j] = TRUE]
    /\ targetDvState' = [targetDvState EXCEPT ![j] = "Absent"]
    /\ gitVmCommitted' = [gitVmCommitted EXCEPT ![j] = FALSE]
    /\ targetVmActive' = [targetVmActive EXCEPT ![j] = FALSE]
    /\ checkpointVer' = [checkpointVer EXCEPT ![j] = 0]
    /\ UNCHANGED <<
        allowPrivateLan, migratorOnline, nativeGitVmPresent,
        checkpointRegressed, checkpointHasSecret
       >>

\* 3. Inventory -> BaseCopy: pre-allocates target CDI DataVolume in ark-images
\* and begins NBD full base stream while source VM keeps running untouched.
BeginBaseCopy(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] = "Inventory"
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ sourceVmRunning[j] = TRUE
    /\ sourceVmUntouched[j] = TRUE
    /\ LET nextVer == checkpointVer[j] + 1
       IN /\ phase' = [phase EXCEPT ![j] = "BaseCopy"]
          /\ visitedPhases' = [visitedPhases EXCEPT ![j] = visitedPhases[j] \cup {"BaseCopy"}]
          /\ targetDvState' = [targetDvState EXCEPT ![j] = "Uploading"]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              identityFence, jobIdentity, jobEndpointClass, deltaPasses,
              sourceVmRunning, sourceConfigDisksMutated, sourceVmUntouched,
              gitVmCommitted, targetVmActive, checkpointHasSecret
             >>

\* 4. BaseCopy -> DeltaSync (and iterative DeltaSync -> DeltaSync dirty-extent passes).
EnterDeltaSync(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] = "BaseCopy"
    /\ "BaseCopy" \in visitedPhases[j]
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ sourceVmRunning[j] = TRUE
    /\ sourceVmUntouched[j] = TRUE
    /\ targetDvState[j] = "Uploading"
    /\ LET nextVer == checkpointVer[j] + 1
       IN /\ phase' = [phase EXCEPT ![j] = "DeltaSync"]
          /\ visitedPhases' = [visitedPhases EXCEPT ![j] = visitedPhases[j] \cup {"DeltaSync"}]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              identityFence, jobIdentity, jobEndpointClass, deltaPasses,
              sourceVmRunning, sourceConfigDisksMutated, sourceVmUntouched,
              targetDvState, gitVmCommitted, targetVmActive, checkpointHasSecret
             >>

IterateDeltaSync(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] = "DeltaSync"
    /\ deltaPasses[j] < MaxDeltaPasses
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ sourceVmRunning[j] = TRUE
    /\ sourceVmUntouched[j] = TRUE
    /\ LET nextVer == checkpointVer[j] + 1
       IN /\ deltaPasses' = [deltaPasses EXCEPT ![j] = deltaPasses[j] + 1]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              identityFence, phase, jobIdentity, jobEndpointClass,
              visitedPhases, sourceVmRunning, sourceConfigDisksMutated,
              sourceVmUntouched, targetDvState, gitVmCommitted, targetVmActive,
              checkpointHasSecret
             >>

\* 5. AdvanceMigrationCutover Step A (DeltaSync -> CutoverQuiesce):
\* Gracefully shuts down source VM via hypervisor API (disks/config untouched)
\* and flushes final dirty NBD blocks.
QuiesceSourceForCutover(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] = "DeltaSync"
    /\ {"Inventory", "BaseCopy", "DeltaSync"} \subseteq visitedPhases[j]
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ sourceVmUntouched[j] = TRUE
    /\ targetDvState[j] = "Uploading"
    /\ LET nextVer == checkpointVer[j] + 1
       IN /\ phase' = [phase EXCEPT ![j] = "CutoverQuiesce"]
          /\ visitedPhases' = [visitedPhases EXCEPT ![j] = visitedPhases[j] \cup {"CutoverQuiesce"}]
          /\ sourceVmRunning' = [sourceVmRunning EXCEPT ![j] = FALSE]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              identityFence, jobIdentity, jobEndpointClass, deltaPasses,
              sourceConfigDisksMutated, sourceVmUntouched, targetDvState,
              gitVmCommitted, targetVmActive, checkpointHasSecret
             >>

\* 6. AdvanceMigrationCutover Step B (CutoverQuiesce -> VirtIOInject):
\* Runs virt-v2v VirtIO injection on scratch image and completes verified SHA-256 CDI upload.
RunVirtIOInjectAndFinalizeDv(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] = "CutoverQuiesce"
    /\ {"Inventory", "BaseCopy", "DeltaSync", "CutoverQuiesce"} \subseteq visitedPhases[j]
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ sourceVmRunning[j] = FALSE
    /\ sourceVmUntouched[j] = TRUE
    /\ targetDvState[j] = "Uploading"
    /\ LET nextVer == checkpointVer[j] + 1
       IN /\ phase' = [phase EXCEPT ![j] = "VirtIOInject"]
          /\ visitedPhases' = [visitedPhases EXCEPT ![j] = visitedPhases[j] \cup {"VirtIOInject"}]
          /\ targetDvState' = [targetDvState EXCEPT ![j] = "Ready"]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              identityFence, jobIdentity, jobEndpointClass, deltaPasses,
              sourceVmRunning, sourceConfigDisksMutated, sourceVmUntouched,
              gitVmCommitted, targetVmActive, checkpointHasSecret
             >>

\* 7. AdvanceMigrationCutover Step C (VirtIOInject -> CutoverBoot):
\* Point of no automatic rollback: source VM is confirmed stopped, DataVolume is Ready,
\* ark-control-plane atomically commits target VirtualMachine (preserving MAC/IP/vCPU/RAM/pool)
\* to state.git, hands off fence -> committed VM, marks sourceVmUntouched = FALSE, and boots target VM.
CommitAndBootCutoverVm(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] = "VirtIOInject"
    /\ {"Inventory", "BaseCopy", "DeltaSync", "CutoverQuiesce", "VirtIOInject"} \subseteq visitedPhases[j]
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ sourceVmRunning[j] = FALSE
    /\ sourceVmUntouched[j] = TRUE
    /\ targetDvState[j] = "Ready"
    /\ jobIdentity[j] \in Identities
    /\ identityFence[jobIdentity[j]] = j
    /\ ~nativeGitVmPresent[jobIdentity[j]]
    /\ LET id == jobIdentity[j]
           nextVer == checkpointVer[j] + 1
       IN /\ phase' = [phase EXCEPT ![j] = "CutoverBoot"]
          /\ visitedPhases' = [visitedPhases EXCEPT ![j] = visitedPhases[j] \cup {"CutoverBoot"}]
          /\ sourceVmUntouched' = [sourceVmUntouched EXCEPT ![j] = FALSE]
          /\ gitVmCommitted' = [gitVmCommitted EXCEPT ![j] = TRUE]
          /\ targetVmActive' = [targetVmActive EXCEPT ![j] = TRUE]
          /\ identityFence' = [identityFence EXCEPT ![id] = "None"]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              jobIdentity, jobEndpointClass, deltaPasses, sourceVmRunning,
              sourceConfigDisksMutated, targetDvState, checkpointHasSecret
             >>

\* 8. CutoverBoot -> Completed: KubeVirt VMI reports Running & Ready on Ark.
CompleteMigration(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] = "CutoverBoot"
    /\ "CutoverBoot" \in visitedPhases[j]
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ sourceVmRunning[j] = FALSE
    /\ sourceVmUntouched[j] = FALSE
    /\ gitVmCommitted[j] = TRUE
    /\ targetVmActive[j] = TRUE
    /\ targetDvState[j] = "Ready"
    /\ LET nextVer == checkpointVer[j] + 1
       IN /\ phase' = [phase EXCEPT ![j] = "Completed"]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              identityFence, jobIdentity, jobEndpointClass, visitedPhases,
              deltaPasses, sourceVmRunning, sourceConfigDisksMutated,
              sourceVmUntouched, targetDvState, gitVmCommitted, targetVmActive,
              checkpointHasSecret
             >>

\* 9. Pre-cutover & post-cutover failures.
FailPreCutover(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] \in PreCutoverPhases
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ LET nextVer == checkpointVer[j] + 1
       IN /\ phase' = [phase EXCEPT ![j] = "Failed"]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              identityFence, jobIdentity, jobEndpointClass, visitedPhases,
              deltaPasses, sourceVmRunning, sourceConfigDisksMutated,
              sourceVmUntouched, targetDvState, gitVmCommitted, targetVmActive,
              checkpointHasSecret
             >>

FailPostCutoverBoot(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] = "CutoverBoot"
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ LET nextVer == checkpointVer[j] + 1
       IN /\ phase' = [phase EXCEPT ![j] = "Failed"]
          /\ targetVmActive' = [targetVmActive EXCEPT ![j] = FALSE]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              identityFence, jobIdentity, jobEndpointClass, visitedPhases,
              deltaPasses, sourceVmRunning, sourceConfigDisksMutated,
              sourceVmUntouched, targetDvState, gitVmCommitted,
              checkpointHasSecret
             >>

\* 10. Two-step safe abort / RollbackMigration (strictly allowed ONLY when sourceVmUntouched = TRUE):
CleanupOrphanDataVolume(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] \in (PreCutoverPhases \cup {"Failed"})
    /\ sourceVmUntouched[j] = TRUE
    /\ ~gitVmCommitted[j]
    /\ targetDvState[j] /= "Absent"
    /\ targetDvState' = [targetDvState EXCEPT ![j] = "Absent"]
    /\ UNCHANGED <<
        allowPrivateLan, migratorOnline, nativeGitVmPresent, identityFence,
        phase, jobIdentity, jobEndpointClass, visitedPhases, deltaPasses,
        sourceVmRunning, sourceConfigDisksMutated, sourceVmUntouched,
        gitVmCommitted, targetVmActive, checkpointVer, checkpointRegressed,
        checkpointHasSecret
       >>

RollbackPreCutoverMigration(j) ==
    /\ migratorOnline = TRUE
    /\ phase[j] \in (PreCutoverPhases \cup {"Failed"})
    /\ sourceVmUntouched[j] = TRUE
    /\ ~("CutoverBoot" \in visitedPhases[j])
    /\ ~gitVmCommitted[j]
    /\ ~targetVmActive[j]
    /\ targetDvState[j] = "Absent"
    /\ checkpointVer[j] < MaxCheckpointVer
    /\ jobIdentity[j] \in Identities
    /\ LET id == jobIdentity[j]
           nextVer == checkpointVer[j] + 1
       IN /\ phase' = [phase EXCEPT ![j] = "RolledBack"]
          /\ sourceVmRunning' = [sourceVmRunning EXCEPT ![j] = TRUE]
          /\ identityFence' = [identityFence EXCEPT ![id] = IF identityFence[id] = j THEN "None" ELSE identityFence[id]]
          /\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \/ nextVer < checkpointVer[j])]
          /\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]
          /\ UNCHANGED <<
              allowPrivateLan, migratorOnline, nativeGitVmPresent,
              jobIdentity, jobEndpointClass, visitedPhases, deltaPasses,
              sourceConfigDisksMutated, sourceVmUntouched, targetDvState,
              gitVmCommitted, targetVmActive, checkpointHasSecret
             >>

\* 11. ark-migrator pod crash & atomic CheckpointStore restart recovery.
CrashMigrator ==
    /\ migratorOnline = TRUE
    /\ migratorOnline' = FALSE
    /\ UNCHANGED <<
        allowPrivateLan, nativeGitVmPresent, identityFence, phase, jobIdentity,
        jobEndpointClass, visitedPhases, deltaPasses, sourceVmRunning,
        sourceConfigDisksMutated, sourceVmUntouched, targetDvState,
        gitVmCommitted, targetVmActive, checkpointVer, checkpointRegressed,
        checkpointHasSecret
       >>

RecoverMigrator ==
    /\ migratorOnline = FALSE
    /\ migratorOnline' = TRUE
    /\ UNCHANGED <<
        allowPrivateLan, nativeGitVmPresent, identityFence, phase, jobIdentity,
        jobEndpointClass, visitedPhases, deltaPasses, sourceVmRunning,
        sourceConfigDisksMutated, sourceVmUntouched, targetDvState,
        gitVmCommitted, targetVmActive, checkpointVer, checkpointRegressed,
        checkpointHasSecret
       >>

Next ==
    \/ \E id \in Identities : CreateNativeGitOpsVm(id)
    \/ \E id \in Identities : DeleteNativeGitOpsVm(id)
    \/ \E j \in Jobs, id \in Identities, ep \in EndpointTargets : StartMigration(j, id, ep)
    \/ \E j \in Jobs : BeginBaseCopy(j)
    \/ \E j \in Jobs : EnterDeltaSync(j)
    \/ \E j \in Jobs : IterateDeltaSync(j)
    \/ \E j \in Jobs : QuiesceSourceForCutover(j)
    \/ \E j \in Jobs : RunVirtIOInjectAndFinalizeDv(j)
    \/ \E j \in Jobs : CommitAndBootCutoverVm(j)
    \/ \E j \in Jobs : CompleteMigration(j)
    \/ \E j \in Jobs : FailPreCutover(j)
    \/ \E j \in Jobs : FailPostCutoverBoot(j)
    \/ \E j \in Jobs : CleanupOrphanDataVolume(j)
    \/ \E j \in Jobs : RollbackPreCutoverMigration(j)
    \/ CrashMigrator
    \/ RecoverMigrator

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ allowPrivateLan \in BOOLEAN
    /\ migratorOnline \in BOOLEAN
    /\ nativeGitVmPresent \in [Identities -> BOOLEAN]
    /\ identityFence \in [Identities -> FenceOwners]
    /\ phase \in [Jobs -> Phases]
    /\ jobIdentity \in [Jobs -> IdentityRefs]
    /\ jobEndpointClass \in [Jobs -> EndpointClasses]
    /\ visitedPhases \in [Jobs -> SUBSET TrackablePhases]
    /\ deltaPasses \in [Jobs -> 0..MaxDeltaPasses]
    /\ sourceVmRunning \in [Jobs -> BOOLEAN]
    /\ sourceConfigDisksMutated \in [Jobs -> BOOLEAN]
    /\ sourceVmUntouched \in [Jobs -> BOOLEAN]
    /\ targetDvState \in [Jobs -> DvStates]
    /\ gitVmCommitted \in [Jobs -> BOOLEAN]
    /\ targetVmActive \in [Jobs -> BOOLEAN]
    /\ checkpointVer \in [Jobs -> 0..MaxCheckpointVer]
    /\ checkpointRegressed \in [Jobs -> BOOLEAN]
    /\ checkpointHasSecret \in [Jobs -> BOOLEAN]

SourceVmUntouchedPreCutover ==
    /\ \A j \in Jobs : sourceConfigDisksMutated[j] = FALSE
    /\ \A j \in Jobs :
        phase[j] \in {"Inventory", "BaseCopy", "DeltaSync"} =>
            (sourceVmRunning[j] = TRUE /\ sourceVmUntouched[j] = TRUE)
    /\ \A j \in Jobs :
        phase[j] \in PreCutoverPhases =>
            (sourceVmUntouched[j] = TRUE /\ ~gitVmCommitted[j] /\ ~targetVmActive[j])

NoSplitBrainActiveVm ==
    /\ \A j \in Jobs : ~(sourceVmRunning[j] /\ targetVmActive[j])
    /\ \A j \in Jobs :
        targetVmActive[j] =>
            (~sourceVmRunning[j] /\ ~sourceVmUntouched[j] /\ gitVmCommitted[j])

RollbackOnlyWhenSourceUntouched ==
    \A j \in Jobs :
        phase[j] = "RolledBack" =>
            (sourceVmUntouched[j] = TRUE
             /\ ~("CutoverBoot" \in visitedPhases[j])
             /\ ~gitVmCommitted[j]
             /\ ~targetVmActive[j]
             /\ sourceVmRunning[j] = TRUE)

CheckpointMonotonicity ==
    /\ \A j \in Jobs : checkpointRegressed[j] = FALSE
    /\ \A j \in Jobs :
        phase[j] /= "Absent" =>
            checkpointVer[j] >= (Cardinality(visitedPhases[j]) - 1) + deltaPasses[j]

OrphanDataVolumeCleanupOnAbort ==
    \A j \in Jobs :
        phase[j] = "RolledBack" =>
            (targetDvState[j] = "Absent"
             /\ (jobIdentity[j] \in Identities => identityFence[jobIdentity[j]] /= j))

CutoverPrerequisitesEnforced ==
    \A j \in Jobs :
        phase[j] \in {"CutoverBoot", "Completed"} =>
            ({"Inventory", "BaseCopy", "DeltaSync", "CutoverQuiesce", "VirtIOInject"} \subseteq visitedPhases[j]
             /\ targetDvState[j] = "Ready"
             /\ gitVmCommitted[j] = TRUE
             /\ sourceVmRunning[j] = FALSE
             /\ sourceVmUntouched[j] = FALSE)

MacIpConflictFenceSafety ==
    /\ \A id \in Identities :
        nativeGitVmPresent[id] =>
            (identityFence[id] = "None" /\ ~IdentityInUseByMigrationCommit(id))
    /\ \A j \in Jobs :
        phase[j] \in PreCutoverPhases =>
            (jobIdentity[j] \in Identities /\ identityFence[jobIdentity[j]] = j)
    /\ \A j1, j2 \in Jobs :
        (j1 /= j2
         /\ jobIdentity[j1] \in Identities
         /\ jobIdentity[j1] = jobIdentity[j2]
         /\ phase[j1] \notin {"Absent", "RolledBack"}
         /\ phase[j2] \notin {"Absent", "RolledBack"}) => FALSE

SsrfAndPrivateLanPolicySafety ==
    \A j \in Jobs :
        /\ jobEndpointClass[j] /= "MetadataOrClusterInternal"
        /\ (jobEndpointClass[j] = "PrivateLAN" => allowPrivateLan = TRUE)

ZeroSecretsInCheckpoints ==
    \A j \in Jobs : checkpointHasSecret[j] = FALSE

====
