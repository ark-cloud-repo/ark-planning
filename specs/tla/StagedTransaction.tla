---- MODULE StagedTransaction ----
EXTENDS Integers, FiniteSets

CONSTANTS TxIDs, Resources, IPs, MaxSpec, MaxRevs

VARIABLES
    txOrigin,
    txMode,
    txActor,
    txPhase,
    txTenant,
    autoCommit,
    txSourceGhostID,
    ghostDraftID,
    ghostConfirmed,
    ghostStatus,
    ghostOwnerActor,
    ghostBoundTenant,
    ghostDryRunPassed,
    ghostExpectedHead,
    ghostBoundTargets,
    ghostBoundOpKind,
    ghostBoundReqIP,
    ghostBoundReqSpec,
    ghostRejectObserved,
    stagedValidated,
    txExpectedHead,
    txCommitRev,
    rollbackCommitRev,
    txEdited,
    txTargets,
    txOpKind,
    txReqIP,
    txReqSpec,
    txLockCursor,
    txClaimedIPs,
    gitLease,
    ipLock,
    clusterState,
    liveIP,
    desiredIP,
    committedSpec,
    resourceLastRev,
    prevSpec,
    prevIP,
    treeRev,
    commitCount,
    snapState,
    firstSnapState,
    snapRecorded,
    crashUsed,
    handoffCompetingClaimChecked,
    overlapHoldRes,
    overlapHoldIP,
    deferredReleaseIP,
    overlapProbeUsed

vars == <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

Specs == 1..MaxSpec
Origins == {"None", "UserImmediate", "UserStaged", "JevGhost"}
Modes == {"NONE", "IMMEDIATE", "STAGED"}
Actors == {"None", "alice", "bob"}
GhostStatuses == {"None", "Issued", "InFlight", "Consumed", "Expired"}
GhostViolations == {"MissingGhostID", "WrongActor", "WrongMode", "Unconfirmed", "Expired", "ReplayOrInFlight"}
Phases == {
    "Idle", "Drafting", "Locking", "DryRun", "LeaseHeld",
    "CommittedUnwatched", "CrashedUnwatched", "Monitoring",
    "Done", "Degraded", "Restoring", "RollingBackRuntime", "RollbackConflict",
    "Aborted", "RejectedStaleHead", "RejectedGhostPolicy", "Reverted"
}
OpKinds == {"None", "Create", "Update", "Delete"}
ClusterStates == {"Absent", "Provisioning", "Running", "Deleting", "Degraded", "Deleted"}

EmptyOpMap == [r \in Resources |-> "None"]
EmptyIPMap == [r \in Resources |-> "None"]
EmptySpecMap == [r \in Resources |-> 0]
EmptySnap == [r \in Resources |-> [present |-> FALSE, ip |-> "None", spec |-> 0]]

BasePlanChoices ==
    ({<<"Create", ip>> : ip \in IPs})
    \cup ({<<"Update", ip>> : ip \in IPs})
    \cup {<<"Delete", "None">>}

UpdateDefaultSpec == IF MaxSpec >= 2 THEN 2 ELSE 1

SingleResChoices ==
    ({<<"Create", ip, 1>> : ip \in IPs})
    \cup ({<<"Update", ip, sp>> : ip \in IPs, sp \in Specs})
    \cup {<<"Delete", "None", 0>>}

UserCandidatePlans ==
    { [ targets |-> {r \in Resources : choice[r][1] # "None"},
        opMap   |-> [r \in Resources |-> choice[r][1]],
        ipMap   |-> [r \in Resources |-> choice[r][2]],
        specMap |-> [r \in Resources |->
                        CASE choice[r][1] = "Create" -> 1
                          [] choice[r][1] = "Update" -> UpdateDefaultSpec
                          [] OTHER -> 0] ] :
      choice \in { f \in [Resources -> BasePlanChoices \cup {<<"None", "None">>}] :
                    /\ \E r \in Resources : f[r][1] # "None"
                    /\ \A r1, r2 \in Resources :
                        (r1 # r2 /\ f[r1][2] # "None" /\ f[r2][2] # "None") => f[r1][2] # f[r2][2] } }

GhostCandidatePlans ==
    { [ targets |-> {r \in Resources : choice[r][1] # "None"},
        opMap   |-> [r \in Resources |-> choice[r][1]],
        ipMap   |-> [r \in Resources |-> choice[r][2]],
        specMap |-> [r \in Resources |->
                        IF choice[r][1] \in {"Create", "Update"} THEN sp ELSE 0] ] :
      choice \in { f \in [Resources -> BasePlanChoices \cup {<<"None", "None">>}] :
                    /\ \E r \in Resources : f[r][1] # "None"
                    /\ \A r1, r2 \in Resources :
                        (r1 # r2 /\ f[r1][2] # "None" /\ f[r2][2] # "None") => f[r1][2] # f[r2][2] },
      sp \in Specs }

SnapShapes == [Resources -> [present : BOOLEAN, ip : IPs \cup {"None"}, spec : 0..MaxSpec]]

CommittedInFlightPhases == {"CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Degraded", "Restoring"}

ResourceHasUnsettledTx(r) ==
    \E t \in TxIDs :
        /\ r \in txTargets[t]
        /\ (\/ (txPhase[t] = "Locking" /\ r \notin txLockCursor[t])
            \/ txPhase[t] \in {"DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Degraded", "Restoring", "RollingBackRuntime", "RollbackConflict"})

ResourceHasNonSupersededUnsettledTx(r) ==
    \E t \in TxIDs :
        /\ r \in txTargets[t]
        /\ (\/ (txPhase[t] = "Locking" /\ r \notin txLockCursor[t])
            \/ txPhase[t] \in {"DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "RollingBackRuntime"}
            \/ (txPhase[t] \in {"Monitoring", "Degraded", "Restoring", "RollbackConflict"}
                /\ resourceLastRev[r] = txCommitRev[t]))

ResourceLockedByOtherTx(r, excludeTx) ==
    \E other \in TxIDs \ {excludeTx} :
        /\ r \in txTargets[other]
        /\ (\/ (txPhase[other] = "Locking" /\ r \notin txLockCursor[other])
            \/ txPhase[other] \in {"DryRun", "LeaseHeld", "CrashedUnwatched", "RollingBackRuntime"}
            \/ (txPhase[other] = "CommittedUnwatched" /\ txOpKind[other][r] = "Delete")
            \/ (txPhase[other] \in {"Restoring", "RollbackConflict"}
                /\ resourceLastRev[r] = txCommitRev[other])
            \/ (txPhase[other] \in {"Monitoring", "Degraded"}
                /\ resourceLastRev[r] = txCommitRev[other]
                /\ txOpKind[other][r] = "Delete"))

NonSupersededActiveHoldOnRes(excludeSet, r, ip) ==
    \E u \in TxIDs \ excludeSet :
        /\ r \in txTargets[u]
        /\ \/ (/\ ((txPhase[u] = "Locking" /\ r \notin txLockCursor[u]) \/ txPhase[u] \in {"DryRun", "LeaseHeld"})
               /\ txReqIP[u][r] = ip)
           \/ (/\ txPhase[u] \in {"CommittedUnwatched", "CrashedUnwatched"}
               /\ (txReqIP[u][r] = ip \/ prevIP[u][r] = ip))
           \/ (/\ txPhase[u] \in {"Monitoring", "Degraded", "Restoring", "RollbackConflict"}
               /\ resourceLastRev[r] = txCommitRev[u]
               /\ (txReqIP[u][r] = ip \/ prevIP[u][r] = ip))
           \/ (/\ txPhase[u] = "RollingBackRuntime"
               /\ (txReqIP[u][r] = ip \/ prevIP[u][r] = ip))

TargetSupersededBySettledTx(t, r) ==
    /\ resourceLastRev[r] > txCommitRev[t]
    /\ \E u \in TxIDs \ {t} :
        /\ txPhase[u] \in {"Done", "Reverted"}
        /\ (txCommitRev[u] = resourceLastRev[r] \/ rollbackCommitRev[u] = resourceLastRev[r])

ActiveRollbackReserves(excludeTx) ==
    Cardinality({other \in TxIDs \ {excludeTx} :
        /\ txPhase[other] \in CommittedInFlightPhases
        /\ \A r \in txTargets[other] : resourceLastRev[r] = txCommitRev[other]})

ActiveRollbackReservesForCommit(t) ==
    Cardinality({other \in TxIDs \ {t} :
        /\ txPhase[other] \in CommittedInFlightPhases
        /\ txTargets[other] \cap txTargets[t] = {}
        /\ \A r \in txTargets[other] : resourceLastRev[r] = txCommitRev[other]})

MatchesUnconsumedGhostDigest(targets, opMap, ipMap, specMap) ==
    /\ ghostStatus \in {"Issued", "InFlight", "Expired"}
    /\ targets = ghostBoundTargets
    /\ opMap = ghostBoundOpKind
    /\ ipMap = ghostBoundReqIP
    /\ specMap = ghostBoundReqSpec

RequiresGhostGate(t) ==
    \/ txOrigin[t] = "JevGhost"
    \/ txSourceGhostID[t] # "None"
    \/ ghostDraftID[t] # "None"
    \/ MatchesUnconsumedGhostDigest(txTargets[t], txOpKind[t], txReqIP[t], txReqSpec[t])

Init ==
    /\ txOrigin = [t \in TxIDs |-> "None"]
    /\ txMode = [t \in TxIDs |-> "NONE"]
    /\ txActor = [t \in TxIDs |-> "None"]
    /\ txPhase = [t \in TxIDs |-> "Idle"]
    /\ txTenant = [t \in TxIDs |-> "None"]
    /\ autoCommit = [t \in TxIDs |-> FALSE]
    /\ txSourceGhostID = [t \in TxIDs |-> "None"]
    /\ ghostDraftID = [t \in TxIDs |-> "None"]
    /\ ghostConfirmed = [t \in TxIDs |-> FALSE]
    /\ ghostStatus = "None"
    /\ ghostOwnerActor = "None"
    /\ ghostBoundTenant = "None"
    /\ ghostDryRunPassed = FALSE
    /\ ghostExpectedHead = -1
    /\ ghostBoundTargets = {}
    /\ ghostBoundOpKind = EmptyOpMap
    /\ ghostBoundReqIP = EmptyIPMap
    /\ ghostBoundReqSpec = EmptySpecMap
    /\ ghostRejectObserved = FALSE
    /\ stagedValidated = [t \in TxIDs |-> FALSE]
    /\ txExpectedHead = [t \in TxIDs |-> -1]
    /\ txCommitRev = [t \in TxIDs |-> 0]
    /\ rollbackCommitRev = [t \in TxIDs |-> 0]
    /\ txEdited = [t \in TxIDs |-> FALSE]
    /\ txTargets = [t \in TxIDs |-> {}]
    /\ txOpKind = [t \in TxIDs |-> EmptyOpMap]
    /\ txReqIP = [t \in TxIDs |-> EmptyIPMap]
    /\ txReqSpec = [t \in TxIDs |-> EmptySpecMap]
    /\ txLockCursor = [t \in TxIDs |-> {}]
    /\ txClaimedIPs = [t \in TxIDs |-> {}]
    /\ gitLease = "Free"
    /\ ipLock = [ip \in IPs |-> "Free"]
    /\ clusterState = [r \in Resources |-> "Absent"]
    /\ liveIP = [r \in Resources |-> "None"]
    /\ desiredIP = [r \in Resources |-> "None"]
    /\ committedSpec = [r \in Resources |-> 0]
    /\ resourceLastRev = [r \in Resources |-> 0]
    /\ prevSpec = [t \in TxIDs |-> EmptySpecMap]
    /\ prevIP = [t \in TxIDs |-> EmptyIPMap]
    /\ treeRev = 0
    /\ commitCount = 0
    /\ snapState = [k \in 0..MaxRevs |-> EmptySnap]
    /\ firstSnapState = [k \in 0..MaxRevs |-> EmptySnap]
    /\ snapRecorded = [k \in 0..MaxRevs |-> (k = 0)]
    /\ crashUsed = FALSE
    /\ handoffCompetingClaimChecked = FALSE
    /\ overlapHoldRes = "None"
    /\ overlapHoldIP = "None"
    /\ deferredReleaseIP = {}
    /\ overlapProbeUsed = FALSE

NoIntraBatchIPReuse(targets, opMap, ipMap) ==
    /\ \A r1, r2 \in targets :
        (r1 # r2 /\ ipMap[r1] # "None" /\ ipMap[r2] # "None") => ipMap[r1] # ipMap[r2]
    /\ \A r1 \in targets, r2 \in Resources :
        (r1 # r2 /\ ipMap[r1] # "None") =>
            /\ (liveIP[r2] # "None" => ipMap[r1] # liveIP[r2])
            /\ (desiredIP[r2] # "None" => ipMap[r1] # desiredIP[r2])
            /\ ipLock[ipMap[r1]] # r2

ValidOpPlan(targets, opMap, ipMap, specMap) ==
    /\ targets # {}
    /\ \A r \in Resources :
        IF r \in targets
        THEN /\ opMap[r] \in {"Create", "Update", "Delete"}
             /\ (opMap[r] = "Create" =>
                    /\ clusterState[r] \in {"Absent", "Deleted"}
                    /\ committedSpec[r] = 0
                    /\ liveIP[r] = "None"
                    /\ desiredIP[r] = "None"
                    /\ ipMap[r] \in IPs
                    /\ specMap[r] \in Specs)
             /\ (opMap[r] = "Update" =>
                    /\ clusterState[r] = "Running"
                    /\ liveIP[r] \in IPs
                    /\ desiredIP[r] \in IPs
                    /\ ipMap[r] \in IPs
                    /\ specMap[r] \in Specs
                    /\ (ipMap[r] # desiredIP[r] \/ specMap[r] # committedSpec[r]))
             /\ (opMap[r] = "Delete" =>
                    /\ desiredIP[r] \in IPs
                    /\ committedSpec[r] \in Specs
                    /\ clusterState[r] \in {"Running", "Provisioning", "Degraded"}
                    /\ liveIP[r] \in IPs \cup {"None"}
                    /\ ipMap[r] = "None"
                    /\ specMap[r] = 0)
        ELSE /\ opMap[r] = "None"
             /\ ipMap[r] = "None"
             /\ specMap[r] = 0
    /\ NoIntraBatchIPReuse(targets, opMap, ipMap)

NoCrashPending ==
    ~\E t \in TxIDs : txPhase[t] = "CrashedUnwatched"

SymmetryFirstTx(t) ==
    (\A other \in TxIDs : txPhase[other] = "Idle") => (t = CHOOSE first \in TxIDs : TRUE)

FirstRes == CHOOSE r \in Resources : TRUE
FirstIP == CHOOSE ip \in IPs : TRUE

InitialClusterSymmetry(targets, ipMap) ==
    (treeRev = 0 /\ (\A o \in TxIDs : txPhase[o] = "Idle")) =>
        /\ FirstRes \in targets
        /\ ipMap[FirstRes] = FirstIP

SeedRunningWorkload(r, ip, sp) ==
    /\ NoCrashPending
    /\ treeRev = 0
    /\ MaxRevs > 0
    /\ ghostStatus = "None"
    /\ \A o \in TxIDs : txPhase[o] = "Idle"
    /\ r = FirstRes
    /\ ip = FirstIP
    /\ sp = 1
    /\ LET nextRev == 1
           nextSnap == [EmptySnap EXCEPT ![r] = [present |-> TRUE, ip |-> ip, spec |-> sp]]
       IN
       /\ treeRev' = nextRev
       /\ commitCount' = 1
       /\ clusterState' = [clusterState EXCEPT ![r] = "Running"]
       /\ liveIP' = [liveIP EXCEPT ![r] = ip]
       /\ desiredIP' = [desiredIP EXCEPT ![r] = ip]
       /\ committedSpec' = [committedSpec EXCEPT ![r] = sp]
       /\ resourceLastRev' = [resourceLastRev EXCEPT ![r] = nextRev]
       /\ ipLock' = [ipLock EXCEPT ![ip] = r]
       /\ snapState' = [snapState EXCEPT ![nextRev] = nextSnap]
       /\ firstSnapState' = [firstSnapState EXCEPT ![nextRev] =
            IF ~snapRecorded[nextRev] THEN nextSnap ELSE firstSnapState[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, prevSpec, prevIP, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

StageUserCart(t, targets, opMap, ipMap, specMap) ==
    /\ NoCrashPending
    /\ SymmetryFirstTx(t)
    /\ InitialClusterSymmetry(targets, ipMap)
    /\ txPhase[t] = "Idle"
    /\ treeRev + 2 <= MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap, specMap)
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "UserStaged"]
    /\ txMode' = [txMode EXCEPT ![t] = "STAGED"]
    /\ txActor' = [txActor EXCEPT ![t] = "alice"]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Drafting"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "prod-core"]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ txSourceGhostID' = [txSourceGhostID EXCEPT ![t] = "None"]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "None"]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ txCommitRev' = [txCommitRev EXCEPT ![t] = 0]
    /\ rollbackCommitRev' = [rollbackCommitRev EXCEPT ![t] = 0]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txReqSpec' = [txReqSpec EXCEPT ![t] = specMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

StartImmediateSingleOp(t, r, opKind, ip, sp) ==
    LET targets == {r}
        opMap == [x \in Resources |-> IF x = r THEN opKind ELSE "None"]
        ipMap == [x \in Resources |-> IF x = r THEN ip ELSE "None"]
        specMap == [x \in Resources |-> IF x = r THEN sp ELSE 0]
    IN
    /\ NoCrashPending
    /\ SymmetryFirstTx(t)
    /\ InitialClusterSymmetry(targets, ipMap)
    /\ txPhase[t] = "Idle"
    /\ treeRev + 2 <= MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap, specMap)
    /\ ~MatchesUnconsumedGhostDigest(targets, opMap, ipMap, specMap)
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "UserImmediate"]
    /\ txMode' = [txMode EXCEPT ![t] = "IMMEDIATE"]
    /\ txActor' = [txActor EXCEPT ![t] = "alice"]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "prod-core"]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ txSourceGhostID' = [txSourceGhostID EXCEPT ![t] = "None"]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "None"]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ txCommitRev' = [txCommitRev EXCEPT ![t] = 0]
    /\ rollbackCommitRev' = [rollbackCommitRev EXCEPT ![t] = 0]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txReqSpec' = [txReqSpec EXCEPT ![t] = specMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = targets]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

CompileJevGhostIntent(t, targets, opMap, ipMap, specMap) ==
    /\ NoCrashPending
    /\ SymmetryFirstTx(t)
    /\ InitialClusterSymmetry(targets, ipMap)
    /\ txPhase[t] = "Idle"
    /\ ghostStatus = "None"
    /\ treeRev + 2 <= MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap, specMap)
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "JevGhost"]
    /\ txMode' = [txMode EXCEPT ![t] = "STAGED"]
    /\ txActor' = [txActor EXCEPT ![t] = "alice"]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Drafting"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "prod-core"]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ txSourceGhostID' = [txSourceGhostID EXCEPT ![t] = "gd1"]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "gd1"]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ ghostStatus' = "Issued"
    /\ ghostOwnerActor' = "alice"
    /\ ghostBoundTenant' = "prod-core"
    /\ ghostDryRunPassed' = FALSE
    /\ ghostExpectedHead' = -1
    /\ ghostBoundTargets' = targets
    /\ ghostBoundOpKind' = opMap
    /\ ghostBoundReqIP' = ipMap
    /\ ghostBoundReqSpec' = specMap
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ txCommitRev' = [txCommitRev EXCEPT ![t] = 0]
    /\ rollbackCommitRev' = [rollbackCommitRev EXCEPT ![t] = 0]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txReqSpec' = [txReqSpec EXCEPT ![t] = specMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostRejectObserved, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

DryRunCheckPassesNow(t) ==
    /\ ValidOpPlan(txTargets[t], txOpKind[t], txReqIP[t], txReqSpec[t])
    /\ \A r \in txTargets[t] :
        /\ overlapHoldRes # r
        /\ ~ResourceLockedByOtherTx(r, t)
        /\ (txOpKind[t][r] = "Create" =>
                /\ ~ResourceHasNonSupersededUnsettledTx(r)
                /\ ipLock[txReqIP[t][r]] = "Free")
        /\ (txOpKind[t][r] = "Update" =>
                /\ ~\E other \in TxIDs \ {t} :
                    /\ r \in txTargets[other]
                    /\ txOpKind[other][r] # "Update"
                    /\ (\/ txPhase[other] = "CommittedUnwatched"
                        \/ (txPhase[other] \in {"Monitoring", "Degraded"}
                            /\ resourceLastRev[r] = txCommitRev[other]))
                /\ ipLock[desiredIP[r]] = r
                /\ ipLock[txReqIP[t][r]] \in {"Free", r})
        /\ (txOpKind[t][r] = "Delete" =>
                /\ desiredIP[r] \in IPs
                /\ committedSpec[r] \in Specs
                /\ clusterState[r] \in {"Running", "Provisioning", "Degraded"}
                /\ ipLock[desiredIP[r]] = r
                /\ (liveIP[r] \in IPs => ipLock[liveIP[r]] = r))

ValidateGhostBlueprint(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "JevGhost"
    /\ txEdited[t] = FALSE
    /\ txSourceGhostID[t] = "gd1"
    /\ ghostDraftID[t] = "gd1"
    /\ ghostStatus = "Issued"
    /\ txActor[t] = ghostOwnerActor
    /\ txTenant[t] = ghostBoundTenant
    /\ ghostDryRunPassed = FALSE
    /\ DryRunCheckPassesNow(t)
    /\ ghostDryRunPassed' = TRUE
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ ghostExpectedHead' = treeRev
    /\ ghostBoundTargets' = txTargets[t]
    /\ ghostBoundOpKind' = txOpKind[t]
    /\ ghostBoundReqIP' = txReqIP[t]
    /\ ghostBoundReqSpec' = txReqSpec[t]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostRejectObserved, stagedValidated, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

RevalidateGhostDraft(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "JevGhost"
    /\ txSourceGhostID[t] = "gd1"
    /\ ghostDraftID[t] = "gd1"
    /\ ghostStatus = "Issued"
    /\ txActor[t] = ghostOwnerActor
    /\ txTenant[t] = ghostBoundTenant
    /\ (txEdited[t] = TRUE \/ ghostExpectedHead # treeRev)
    /\ (ghostDryRunPassed = FALSE \/ ghostExpectedHead # treeRev)
    /\ DryRunCheckPassesNow(t)
    /\ ghostDryRunPassed' = TRUE
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ ghostExpectedHead' = treeRev
    /\ ghostBoundTargets' = txTargets[t]
    /\ ghostBoundOpKind' = txOpKind[t]
    /\ ghostBoundReqIP' = txReqIP[t]
    /\ ghostBoundReqSpec' = txReqSpec[t]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostRejectObserved, stagedValidated, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

ValidateUserStagedCart(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "UserStaged"
    /\ ~RequiresGhostGate(t)
    /\ stagedValidated[t] = FALSE
    /\ DryRunCheckPassesNow(t)
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = TRUE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

EditDraftCart(t, targets, opMap, ipMap, specMap) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txEdited[t] = FALSE
    /\ (\/ (txOrigin[t] = "JevGhost" /\ ghostStatus = "Issued" /\ ghostDryRunPassed = TRUE)
        \/ (txOrigin[t] = "UserStaged" /\ stagedValidated[t] = TRUE /\
            \A r \in targets : opMap[r] = "Create" => specMap[r] = 1))
    /\ (targets # txTargets[t] \/ opMap # txOpKind[t] \/ ipMap # txReqIP[t] \/ specMap # txReqSpec[t])
    /\ ValidOpPlan(targets, opMap, ipMap, specMap)
    /\ txEdited' = [txEdited EXCEPT ![t] = TRUE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txReqSpec' = [txReqSpec EXCEPT ![t] = specMap]
    /\ ghostDryRunPassed' = IF txOrigin[t] = "JevGhost" THEN FALSE ELSE ghostDryRunPassed
    /\ ghostExpectedHead' = IF txOrigin[t] = "JevGhost" THEN -1 ELSE ghostExpectedHead
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, txCommitRev, rollbackCommitRev, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

ExpireGhostDraft ==
    /\ NoCrashPending
    /\ ghostStatus = "Issued"
    /\ ghostStatus' = "Expired"
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

RejectDraftGhostCommitWithoutID(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ RequiresGhostGate(t)
    /\ ghostRejectObserved = FALSE
    /\ ghostRejectObserved' = TRUE
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

AttemptInvalidGhostCommit(t, violation) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Idle"
    /\ ghostStatus # "None"
    /\ ghostBoundTargets # {}
    /\ CASE violation = "MissingGhostID" -> ghostStatus \in {"Issued", "InFlight", "Expired"}
         [] violation = "WrongActor" -> ghostStatus = "Issued"
         [] violation = "WrongMode" -> ghostStatus = "Issued"
         [] violation = "Unconfirmed" -> ghostStatus = "Issued"
         [] violation = "Expired" -> ghostStatus = "Expired"
         [] violation = "ReplayOrInFlight" -> ghostStatus \in {"InFlight", "Consumed"}
         [] OTHER -> FALSE
    /\ txPhase' = [txPhase EXCEPT ![t] = "RejectedGhostPolicy"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

RetryIssuedGhostDraft(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Idle"
    /\ ghostStatus = "Issued"
    /\ ghostDryRunPassed = TRUE
    /\ ghostExpectedHead >= 0
    /\ ghostBoundTargets # {}
    /\ ~\E other \in TxIDs : txPhase[other] \in {"Drafting", "Locking", "DryRun", "LeaseHeld"} /\ ghostDraftID[other] = "gd1"
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "JevGhost"]
    /\ txMode' = [txMode EXCEPT ![t] = "STAGED"]
    /\ txActor' = [txActor EXCEPT ![t] = ghostOwnerActor]
    /\ txTenant' = [txTenant EXCEPT ![t] = ghostBoundTenant]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ txSourceGhostID' = [txSourceGhostID EXCEPT ![t] = "gd1"]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "gd1"]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = TRUE]
    /\ ghostStatus' = "InFlight"
    /\ txTargets' = [txTargets EXCEPT ![t] = ghostBoundTargets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = ghostBoundOpKind]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ghostBoundReqIP]
    /\ txReqSpec' = [txReqSpec EXCEPT ![t] = ghostBoundReqSpec]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = ghostExpectedHead]
    /\ txCommitRev' = [txCommitRev EXCEPT ![t] = 0]
    /\ rollbackCommitRev' = [rollbackCommitRev EXCEPT ![t] = 0]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = ghostBoundTargets]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

ConfirmGhostAndBeginCommit(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "JevGhost"
    /\ txMode[t] = "STAGED"
    /\ autoCommit[t] = FALSE
    /\ txSourceGhostID[t] = "gd1"
    /\ ghostDraftID[t] = "gd1"
    /\ ghostStatus = "Issued"
    /\ txActor[t] = ghostOwnerActor
    /\ ghostOwnerActor # "None"
    /\ txTenant[t] = ghostBoundTenant
    /\ ghostDryRunPassed = TRUE
    /\ ghostBoundTargets = txTargets[t]
    /\ ghostBoundOpKind = txOpKind[t]
    /\ ghostBoundReqIP = txReqIP[t]
    /\ ghostBoundReqSpec = txReqSpec[t]
    /\ txExpectedHead[t] = ghostExpectedHead
    /\ ghostExpectedHead >= 0
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = TRUE]
    /\ ghostRejectObserved' = FALSE
    /\ ghostStatus' = "InFlight"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = txTargets[t]]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

SubmitValidatedStagedCart(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "UserStaged"
    /\ txMode[t] = "STAGED"
    /\ ~RequiresGhostGate(t)
    /\ stagedValidated[t] = TRUE
    /\ txExpectedHead[t] >= 0
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = txTargets[t]]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

SubmitLegacyStagedCart(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "UserStaged"
    /\ txMode[t] = "STAGED"
    /\ ~RequiresGhostGate(t)
    /\ stagedValidated[t] = FALSE
    /\ txExpectedHead[t] = -1
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = txTargets[t]]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

DiscardDraft(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ ghostRejectObserved' = IF txOrigin[t] = "JevGhost" THEN FALSE ELSE ghostRejectObserved
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "None"]
    /\ txMode' = [txMode EXCEPT ![t] = "NONE"]
    /\ txActor' = [txActor EXCEPT ![t] = "None"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "None"]
    /\ txSourceGhostID' = [txSourceGhostID EXCEPT ![t] = "None"]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "None"]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = {}]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = EmptyOpMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = EmptyIPMap]
    /\ txReqSpec' = [txReqSpec EXCEPT ![t] = EmptySpecMap]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<autoCommit, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, txCommitRev, rollbackCommitRev, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

CanAcquireResourceOp(t, r) ==
    /\ overlapHoldRes # r
    /\ ~ResourceLockedByOtherTx(r, t)
    /\ NoIntraBatchIPReuse(txTargets[t], txOpKind[t], txReqIP[t])
    /\ CASE txOpKind[t][r] = "Create" ->
                /\ ~ResourceHasNonSupersededUnsettledTx(r)
                /\ clusterState[r] \in {"Absent", "Deleted"}
                /\ committedSpec[r] = 0
                /\ liveIP[r] = "None"
                /\ desiredIP[r] = "None"
                /\ ipLock[txReqIP[t][r]] = "Free"
                /\ txReqSpec[t][r] \in Specs
         [] txOpKind[t][r] = "Update" ->
                /\ ~\E other \in TxIDs \ {t} :
                    /\ r \in txTargets[other]
                    /\ txOpKind[other][r] # "Update"
                    /\ (\/ txPhase[other] = "CommittedUnwatched"
                        \/ (txPhase[other] \in {"Monitoring", "Degraded"}
                            /\ resourceLastRev[r] = txCommitRev[other]))
                /\ clusterState[r] = "Running"
                /\ liveIP[r] \in IPs
                /\ desiredIP[r] \in IPs
                /\ ipLock[desiredIP[r]] = r
                /\ ipLock[txReqIP[t][r]] \in {"Free", r}
                /\ txReqSpec[t][r] \in Specs
                /\ (txReqIP[t][r] # desiredIP[r] \/ txReqSpec[t][r] # committedSpec[r])
         [] txOpKind[t][r] = "Delete" ->
                /\ desiredIP[r] \in IPs
                /\ committedSpec[r] \in Specs
                /\ clusterState[r] \in {"Running", "Provisioning", "Degraded"}
                /\ ipLock[desiredIP[r]] = r
                /\ (liveIP[r] \in IPs => ipLock[liveIP[r]] = r)
                /\ txReqSpec[t][r] = 0
         [] OTHER -> FALSE

AcquireNextOpLock(t, r) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Locking"
    /\ r \in txLockCursor[t]
    /\ CanAcquireResourceOp(t, r)
    /\ IF (txOpKind[t][r] \in {"Create", "Update"}) /\ ipLock[txReqIP[t][r]] = "Free"
       THEN LET ip == txReqIP[t][r] IN
            /\ ipLock' = [ipLock EXCEPT ![ip] = r]
            /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = @ \cup {ip}]
       ELSE UNCHANGED <<ipLock, txClaimedIPs>>
    /\ LET remaining == txLockCursor[t] \ {r} IN
       /\ txLockCursor' = [txLockCursor EXCEPT ![t] = remaining]
       /\ txPhase' = [txPhase EXCEPT ![t] = IF remaining = {} THEN "DryRun" ELSE "Locking"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

AbortOnLockOrPreFlightConflict(t, r) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Locking"
    /\ r \in txLockCursor[t]
    /\ ~CanAcquireResourceOp(t, r)
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ ghostStatus' = IF ghostDraftID[t] = "gd1" /\ ghostStatus = "InFlight" THEN "Issued" ELSE ghostStatus
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "None"]
    /\ txMode' = [txMode EXCEPT ![t] = "NONE"]
    /\ txActor' = [txActor EXCEPT ![t] = "None"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "None"]
    /\ txSourceGhostID' = [txSourceGhostID EXCEPT ![t] = "None"]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "None"]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = {}]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = EmptyOpMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = EmptyIPMap]
    /\ txReqSpec' = [txReqSpec EXCEPT ![t] = EmptySpecMap]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<autoCommit, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, txCommitRev, rollbackCommitRev, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

FailStage2DryRun(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "DryRun"
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ ghostStatus' = IF ghostDraftID[t] = "gd1" /\ ghostStatus = "InFlight" THEN "Issued" ELSE ghostStatus
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "None"]
    /\ txMode' = [txMode EXCEPT ![t] = "NONE"]
    /\ txActor' = [txActor EXCEPT ![t] = "None"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "None"]
    /\ txSourceGhostID' = [txSourceGhostID EXCEPT ![t] = "None"]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "None"]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = {}]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = EmptyOpMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = EmptyIPMap]
    /\ txReqSpec' = [txReqSpec EXCEPT ![t] = EmptySpecMap]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<autoCommit, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, txCommitRev, rollbackCommitRev, txLockCursor, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

AcquireGitLease(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "DryRun"
    /\ gitLease = "Free"
    /\ gitLease' = t
    /\ txPhase' = [txPhase EXCEPT ![t] = "LeaseHeld"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

RejectStaleHeadUnderLease(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "LeaseHeld"
    /\ gitLease = t
    /\ treeRev # txExpectedHead[t]
    /\ gitLease' = "Free"
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ ghostStatus' = IF ghostDraftID[t] = "gd1" /\ ghostStatus = "InFlight" THEN "Issued" ELSE ghostStatus
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "None"]
    /\ txMode' = [txMode EXCEPT ![t] = "NONE"]
    /\ txActor' = [txActor EXCEPT ![t] = "None"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "None"]
    /\ txSourceGhostID' = [txSourceGhostID EXCEPT ![t] = "None"]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "None"]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = {}]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = EmptyOpMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = EmptyIPMap]
    /\ txReqSpec' = [txReqSpec EXCEPT ![t] = EmptySpecMap]
    /\ txPhase' = [txPhase EXCEPT ![t] = "RejectedStaleHead"]
    /\ UNCHANGED <<autoCommit, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, txCommitRev, rollbackCommitRev, txLockCursor, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

AbortGitCommitFailure(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "LeaseHeld"
    /\ gitLease = t
    /\ gitLease' = "Free"
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ ghostStatus' = IF ghostDraftID[t] = "gd1" /\ ghostStatus = "InFlight" THEN "Issued" ELSE ghostStatus
    /\ IF ghostDraftID[t] = "gd1"
       THEN /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
            /\ txPhase' = [txPhase EXCEPT ![t] = "Drafting"]
            /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, txSourceGhostID, ghostDraftID, stagedValidated, txExpectedHead, txEdited, txTargets, txOpKind, txReqIP, txReqSpec>>
       ELSE /\ txOrigin' = [txOrigin EXCEPT ![t] = "None"]
            /\ txMode' = [txMode EXCEPT ![t] = "NONE"]
            /\ txActor' = [txActor EXCEPT ![t] = "None"]
            /\ txTenant' = [txTenant EXCEPT ![t] = "None"]
            /\ txSourceGhostID' = [txSourceGhostID EXCEPT ![t] = "None"]
            /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "None"]
            /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
            /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
            /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
            /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
            /\ txTargets' = [txTargets EXCEPT ![t] = {}]
            /\ txOpKind' = [txOpKind EXCEPT ![t] = EmptyOpMap]
            /\ txReqIP' = [txReqIP EXCEPT ![t] = EmptyIPMap]
            /\ txReqSpec' = [txReqSpec EXCEPT ![t] = EmptySpecMap]
            /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<autoCommit, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, txCommitRev, rollbackCommitRev, txLockCursor, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

CommitBatchUnderLease(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "LeaseHeld"
    /\ gitLease = t
    /\ txExpectedHead[t] >= 0
    /\ treeRev = txExpectedHead[t]
    /\ (ghostDraftID[t] = "gd1" => ghostStatus = "InFlight")
    /\ treeRev + 2 + ActiveRollbackReservesForCommit(t) <= MaxRevs
    /\ LET nextRev == treeRev + 1
           nextSpec == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Delete" THEN 0 ELSE txReqSpec[t][r]
                ELSE committedSpec[r]]
           nextDesiredIP == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Delete" THEN "None" ELSE txReqIP[t][r]
                ELSE desiredIP[r]]
           nextLastRev == [r \in Resources |->
                IF r \in txTargets[t] THEN nextRev ELSE resourceLastRev[r]]
           nextSnap == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Delete"
                     THEN [present |-> FALSE, ip |-> "None", spec |-> 0]
                     ELSE [present |-> TRUE, ip |-> txReqIP[t][r], spec |-> nextSpec[r]]
                ELSE snapState[treeRev][r]]
       IN
       /\ gitLease' = "Free"
       /\ treeRev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ txCommitRev' = [txCommitRev EXCEPT ![t] = nextRev]
       /\ ghostStatus' = IF ghostDraftID[t] = "gd1" THEN "Consumed" ELSE ghostStatus
       /\ prevSpec' = [prevSpec EXCEPT ![t] = committedSpec]
       /\ prevIP' = [prevIP EXCEPT ![t] = desiredIP]
       /\ committedSpec' = nextSpec
       /\ desiredIP' = nextDesiredIP
       /\ resourceLastRev' = nextLastRev
       /\ clusterState' = [r \in Resources |->
            IF r \in txTargets[t]
            THEN CASE txOpKind[t][r] = "Create" -> "Provisioning"
                   [] txOpKind[t][r] = "Delete" -> IF liveIP[r] = "None" THEN "Deleted" ELSE "Deleting"
                   [] OTHER -> IF liveIP[r] = "None" THEN "Provisioning" ELSE "Running"
            ELSE clusterState[r]]
       /\ snapState' = [snapState EXCEPT ![nextRev] = nextSnap]
       /\ firstSnapState' = [firstSnapState EXCEPT ![nextRev] =
            IF ~snapRecorded[nextRev] THEN nextSnap ELSE firstSnapState[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
       /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] =
            @ \cup {txReqIP[t][r] : r \in {x \in txTargets[t] :
                txOpKind[t][x] \in {"Create", "Update"} /\ txReqIP[t][x] # desiredIP[x]}}]
       /\ txPhase' = [txPhase EXCEPT ![t] = "CommittedUnwatched"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, ipLock, liveIP, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

ObservePriorPodDeleteDuringHandoff(t, r) ==
    /\ NoCrashPending
    /\ txPhase[t] = "CommittedUnwatched"
    /\ r \in txTargets[t]
    /\ txOpKind[t][r] \in {"Update", "Delete"}
    /\ resourceLastRev[r] = txCommitRev[t]
    /\ liveIP[r] # "None"
    /\ clusterState' = [clusterState EXCEPT ![r] =
            IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Provisioning"]
    /\ liveIP' = [liveIP EXCEPT ![r] = "None"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

AttemptCompetingIPClaimDuringHandoff(t, otherRes, ip) ==
    /\ NoCrashPending
    /\ handoffCompetingClaimChecked = FALSE
    /\ txPhase[t] = "CommittedUnwatched"
    /\ otherRes \in Resources \ txTargets[t]
    /\ clusterState[otherRes] \in {"Absent", "Deleted"}
    /\ ~ResourceHasUnsettledTx(otherRes)
    /\ ip \in IPs
    /\ \E r \in txTargets[t] : ip = txReqIP[t][r] \/ ip = desiredIP[r] \/ ip = prevIP[t][r]
    /\ handoffCompetingClaimChecked' = TRUE
    /\ ipLock' = IF ipLock[ip] = "Free" THEN [ipLock EXCEPT ![ip] = otherRes] ELSE ipLock
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

CompleteWatchdogHandoff(t) ==
    LET allSupersededBySettled ==
            /\ txTargets[t] # {}
            /\ \A r \in txTargets[t] : TargetSupersededBySettledTx(t, r)
        handoffRetiredIPs == {ip \in IPs :
            \E r \in txTargets[t] :
                /\ TargetSupersededBySettledTx(t, r)
                /\ ipLock[ip] = r
                /\ (txReqIP[t][r] = ip \/ prevIP[t][r] = ip)
                /\ ip # desiredIP[r]
                /\ ip # liveIP[r]
                /\ ~NonSupersededActiveHoldOnRes({t}, r, ip)}
        heldRetired == handoffRetiredIPs \cap {overlapHoldIP}
        immediateFree == handoffRetiredIPs \ {overlapHoldIP}
        transferredToPreCommit(u) == {ip \in IPs :
            \E r \in txTargets[t] :
                /\ TargetSupersededBySettledTx(t, r)
                /\ ipLock[ip] = r
                /\ (txReqIP[t][r] = ip \/ prevIP[t][r] = ip)
                /\ ip # desiredIP[r]
                /\ ip # liveIP[r]
                /\ ip # overlapHoldIP
                /\ ~NonSupersededActiveHoldOnRes({t, u}, r, ip)
                /\ ((txPhase[u] = "Locking" /\ r \notin txLockCursor[u]) \/ txPhase[u] \in {"DryRun", "LeaseHeld"})
                /\ r \in txTargets[u]
                /\ txReqIP[u][r] = ip}
        supersededClaimedOfT == {ip \in txClaimedIPs[t] :
            \E r \in txTargets[t] :
                /\ TargetSupersededBySettledTx(t, r)
                /\ txReqIP[t][r] = ip}
    IN
    /\ ipLock' = [ip \in IPs |-> IF ip \in immediateFree THEN "Free" ELSE ipLock[ip]]
    /\ deferredReleaseIP' = deferredReleaseIP \cup heldRetired
    /\ IF allSupersededBySettled
       THEN /\ txPhase' = [txPhase EXCEPT ![t] = "Done"]
            /\ txClaimedIPs' = [u \in TxIDs |->
                 IF u = t THEN {} ELSE txClaimedIPs[u] \cup transferredToPreCommit(u)]
            /\ prevSpec' = [prevSpec EXCEPT ![t] = EmptySpecMap]
            /\ prevIP' = [prevIP EXCEPT ![t] = EmptyIPMap]
            /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
            /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
            /\ txTargets' = [txTargets EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN {} ELSE @]
            /\ txOpKind' = [txOpKind EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN EmptyOpMap ELSE @]
            /\ txReqIP' = [txReqIP EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN EmptyIPMap ELSE @]
            /\ txReqSpec' = [txReqSpec EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN EmptySpecMap ELSE @]
            /\ txOrigin' = [txOrigin EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN "None" ELSE @]
            /\ txMode' = [txMode EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN "NONE" ELSE @]
            /\ txActor' = [txActor EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN "None" ELSE @]
            /\ txTenant' = [txTenant EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN "None" ELSE @]
       ELSE /\ txPhase' = [txPhase EXCEPT ![t] = "Monitoring"]
            /\ txClaimedIPs' = [u \in TxIDs |->
                 IF u = t THEN txClaimedIPs[t] \ supersededClaimedOfT
                 ELSE txClaimedIPs[u] \cup transferredToPreCommit(u)]
            /\ prevIP' = [prevIP EXCEPT ![t] =
                 [r \in Resources |->
                     IF r \in txTargets[t] /\ TargetSupersededBySettledTx(t, r)
                     THEN "None"
                     ELSE prevIP[t][r]]]
            /\ UNCHANGED <<prevSpec, txEdited, stagedValidated, txTargets, txOpKind, txReqIP, txReqSpec, txOrigin, txMode, txActor, txTenant>>

RegisterBatchWatchdog(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "CommittedUnwatched"
    /\ CompleteWatchdogHandoff(t)
    /\ handoffCompetingClaimChecked' = FALSE
    /\ UNCHANGED <<autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, txExpectedHead, txCommitRev, rollbackCommitRev, txLockCursor, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, overlapHoldRes, overlapHoldIP, overlapProbeUsed>>

PostCommitCrashBeforeWatchdog(t) ==
    /\ NoCrashPending
    /\ crashUsed = FALSE
    /\ gitLease = "Free"
    /\ txPhase[t] = "CommittedUnwatched"
    /\ LET abortedSet == {x \in TxIDs \ {t} : txPhase[x] \in {"Drafting", "Locking", "DryRun"}}
           uncommittedClaimed == UNION {txClaimedIPs[o] : o \in {x \in TxIDs \ {t} : txPhase[x] \in {"Locking", "DryRun"}}}
       IN
       /\ crashUsed' = TRUE
       /\ handoffCompetingClaimChecked' = FALSE
       /\ ipLock' = [ip \in IPs |-> IF ip \in uncommittedClaimed THEN "Free" ELSE ipLock[ip]]
       /\ txClaimedIPs' = [x \in TxIDs |-> IF x \in abortedSet THEN {} ELSE txClaimedIPs[x]]
       /\ txLockCursor' = [x \in TxIDs |-> IF x \in abortedSet THEN {} ELSE txLockCursor[x]]
       /\ ghostStatus' =
            IF \E x \in TxIDs \ {t} : txPhase[x] \in {"Locking", "DryRun"} /\ ghostDraftID[x] = "gd1" /\ ghostStatus = "InFlight"
            THEN "Issued"
            ELSE ghostStatus
       /\ ghostRejectObserved' = FALSE
       /\ txOrigin' = [x \in TxIDs |-> IF x \in abortedSet THEN "None" ELSE txOrigin[x]]
       /\ txMode' = [x \in TxIDs |-> IF x \in abortedSet THEN "NONE" ELSE txMode[x]]
       /\ txActor' = [x \in TxIDs |-> IF x \in abortedSet THEN "None" ELSE txActor[x]]
       /\ txTenant' = [x \in TxIDs |-> IF x \in abortedSet THEN "None" ELSE txTenant[x]]
       /\ txSourceGhostID' = [x \in TxIDs |-> IF x \in abortedSet THEN "None" ELSE txSourceGhostID[x]]
       /\ ghostDraftID' = [x \in TxIDs |-> IF x \in abortedSet THEN "None" ELSE ghostDraftID[x]]
       /\ ghostConfirmed' = [x \in TxIDs |-> IF x \in abortedSet THEN FALSE ELSE ghostConfirmed[x]]
       /\ stagedValidated' = [x \in TxIDs |-> IF x \in abortedSet THEN FALSE ELSE stagedValidated[x]]
       /\ txExpectedHead' = [x \in TxIDs |-> IF x \in abortedSet THEN -1 ELSE txExpectedHead[x]]
       /\ txEdited' = [x \in TxIDs |-> IF x \in abortedSet THEN FALSE ELSE txEdited[x]]
       /\ txTargets' = [x \in TxIDs |-> IF x \in abortedSet THEN {} ELSE txTargets[x]]
       /\ txOpKind' = [x \in TxIDs |-> IF x \in abortedSet THEN EmptyOpMap ELSE txOpKind[x]]
       /\ txReqIP' = [x \in TxIDs |-> IF x \in abortedSet THEN EmptyIPMap ELSE txReqIP[x]]
       /\ txReqSpec' = [x \in TxIDs |-> IF x \in abortedSet THEN EmptySpecMap ELSE txReqSpec[x]]
       /\ txPhase' = [x \in TxIDs |->
            IF x = t THEN "CrashedUnwatched"
            ELSE IF x \in abortedSet THEN "Aborted"
            ELSE txPhase[x]]
    /\ UNCHANGED <<autoCommit, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, txCommitRev, rollbackCommitRev, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

PostCommitCrashRecover(t) ==
    /\ txPhase[t] = "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ CompleteWatchdogHandoff(t)
    /\ UNCHANGED <<autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, txExpectedHead, txCommitRev, rollbackCommitRev, txLockCursor, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, overlapProbeUsed>>

ShouldRecoverHoldIP(r, ip) ==
    \/ desiredIP[r] = ip
    \/ liveIP[r] = ip
    \/ (\E x \in TxIDs :
            /\ txPhase[x] \in {"Monitoring", "Degraded"}
            /\ r \in txTargets[x]
            /\ resourceLastRev[r] = txCommitRev[x]
            /\ (txReqIP[x][r] = ip \/ prevIP[x][r] = ip))
    \/ (\E x \in TxIDs :
            /\ r \in txTargets[x]
            /\ (txReqIP[x][r] = ip \/ prevIP[x][r] = ip)
            /\ (\/ (txPhase[x] = "RollingBackRuntime" /\ ipLock[ip] = r)
                \/ (txPhase[x] = "RollbackConflict" /\ resourceLastRev[r] = txCommitRev[x] /\ ipLock[ip] = r)))

PostSettleRestartRecover ==
    /\ NoCrashPending
    /\ crashUsed = FALSE
    /\ gitLease = "Free"
    /\ overlapHoldIP = "None"
    /\ ~\E x \in TxIDs : txPhase[x] \in {"CommittedUnwatched", "Restoring"}
    /\ \E s \in TxIDs : txPhase[s] \in {"Done", "Reverted"}
    /\ \E t \in TxIDs :
        /\ txPhase[t] \in {"Monitoring", "Degraded"}
        /\ \E r \in txTargets[t] : resourceLastRev[r] > txCommitRev[t]
    /\ LET abortedSet == {x \in TxIDs : txPhase[x] \in {"Drafting", "Locking", "DryRun"}}
           autoSettledSet == {x \in TxIDs :
                /\ txPhase[x] \in {"Monitoring", "Degraded"}
                /\ txTargets[x] # {}
                /\ \A r \in txTargets[x] : resourceLastRev[r] > txCommitRev[x]}
           partialSupersededSet == {x \in TxIDs :
                /\ txPhase[x] \in {"Monitoring", "Degraded"}
                /\ (\E r \in txTargets[x] : resourceLastRev[r] > txCommitRev[x])
                /\ (\E r \in txTargets[x] : resourceLastRev[r] = txCommitRev[x])}
           rebuiltIPLock == [ip \in IPs |->
                IF \E r \in Resources : ShouldRecoverHoldIP(r, ip)
                THEN CHOOSE r \in Resources : ShouldRecoverHoldIP(r, ip)
                ELSE "Free"]
       IN
       /\ crashUsed' = TRUE
       /\ handoffCompetingClaimChecked' = FALSE
       /\ ipLock' = rebuiltIPLock
       /\ txClaimedIPs' = [x \in TxIDs |->
            IF x \in abortedSet \cup autoSettledSet THEN {}
            ELSE IF x \in partialSupersededSet THEN
                {ip \in txClaimedIPs[x] :
                    \E r \in txTargets[x] :
                        /\ resourceLastRev[r] = txCommitRev[x]
                        /\ txReqIP[x][r] = ip}
            ELSE txClaimedIPs[x]]
       /\ txLockCursor' = [x \in TxIDs |-> IF x \in abortedSet THEN {} ELSE txLockCursor[x]]
       /\ ghostStatus' =
            IF \E x \in TxIDs : txPhase[x] \in {"Locking", "DryRun"} /\ ghostDraftID[x] = "gd1" /\ ghostStatus = "InFlight"
            THEN "Issued"
            ELSE ghostStatus
       /\ ghostRejectObserved' = FALSE
       /\ prevSpec' = [x \in TxIDs |-> IF x \in autoSettledSet THEN EmptySpecMap ELSE prevSpec[x]]
       /\ prevIP' = [x \in TxIDs |->
            IF x \in autoSettledSet THEN EmptyIPMap
            ELSE IF x \in partialSupersededSet THEN
                [r \in Resources |->
                    IF r \in txTargets[x] /\ resourceLastRev[r] = txCommitRev[x]
                    THEN prevIP[x][r]
                    ELSE "None"]
            ELSE prevIP[x]]
       /\ txOrigin' = [x \in TxIDs |->
            IF x \in abortedSet THEN "None"
            ELSE IF x \in autoSettledSet /\ ghostDraftID[x] = "None" THEN "None"
            ELSE txOrigin[x]]
       /\ txMode' = [x \in TxIDs |->
            IF x \in abortedSet THEN "NONE"
            ELSE IF x \in autoSettledSet /\ ghostDraftID[x] = "None" THEN "NONE"
            ELSE txMode[x]]
       /\ txActor' = [x \in TxIDs |->
            IF x \in abortedSet THEN "None"
            ELSE IF x \in autoSettledSet /\ ghostDraftID[x] = "None" THEN "None"
            ELSE txActor[x]]
       /\ txTenant' = [x \in TxIDs |->
            IF x \in abortedSet THEN "None"
            ELSE IF x \in autoSettledSet /\ ghostDraftID[x] = "None" THEN "None"
            ELSE txTenant[x]]
       /\ txSourceGhostID' = [x \in TxIDs |-> IF x \in abortedSet THEN "None" ELSE txSourceGhostID[x]]
       /\ ghostDraftID' = [x \in TxIDs |-> IF x \in abortedSet THEN "None" ELSE ghostDraftID[x]]
       /\ ghostConfirmed' = [x \in TxIDs |-> IF x \in abortedSet THEN FALSE ELSE ghostConfirmed[x]]
       /\ stagedValidated' = [x \in TxIDs |-> IF x \in abortedSet \cup autoSettledSet THEN FALSE ELSE stagedValidated[x]]
       /\ txExpectedHead' = [x \in TxIDs |-> IF x \in abortedSet THEN -1 ELSE txExpectedHead[x]]
       /\ txEdited' = [x \in TxIDs |-> IF x \in abortedSet \cup autoSettledSet THEN FALSE ELSE txEdited[x]]
       /\ txTargets' = [x \in TxIDs |->
            IF x \in abortedSet THEN {}
            ELSE IF x \in autoSettledSet /\ ghostDraftID[x] = "None" THEN {}
            ELSE txTargets[x]]
       /\ txOpKind' = [x \in TxIDs |->
            IF x \in abortedSet THEN EmptyOpMap
            ELSE IF x \in autoSettledSet /\ ghostDraftID[x] = "None" THEN EmptyOpMap
            ELSE txOpKind[x]]
       /\ txReqIP' = [x \in TxIDs |->
            IF x \in abortedSet THEN EmptyIPMap
            ELSE IF x \in autoSettledSet /\ ghostDraftID[x] = "None" THEN EmptyIPMap
            ELSE txReqIP[x]]
       /\ txReqSpec' = [x \in TxIDs |->
            IF x \in abortedSet THEN EmptySpecMap
            ELSE IF x \in autoSettledSet /\ ghostDraftID[x] = "None" THEN EmptySpecMap
            ELSE txReqSpec[x]]
       /\ txPhase' = [x \in TxIDs |->
            IF x \in abortedSet THEN "Aborted"
            ELSE IF x \in autoSettledSet THEN "Done"
            ELSE txPhase[x]]
    /\ UNCHANGED <<autoCommit, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, txCommitRev, rollbackCommitRev, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, treeRev, commitCount, snapState, firstSnapState, snapRecorded, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

TargetNeedsRuntimeObservation(t, r) ==
    /\ r \in txTargets[t]
    /\ (\/ (txPhase[t] \in {"Monitoring", "Degraded"} /\
            resourceLastRev[r] = txCommitRev[t] /\
            (\/ liveIP[r] # desiredIP[r]
             \/ clusterState[r] # (IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Running")))
        \/ (txPhase[t] = "RollingBackRuntime" /\
            (\/ liveIP[r] # desiredIP[r]
             \/ clusterState[r] # (IF txOpKind[t][r] = "Create" THEN "Deleted" ELSE "Running")
             \/ (txReqIP[t][r] \in IPs /\ txReqIP[t][r] \in txClaimedIPs[t]))))

ObserveNicCutoverOrStop(t, r) ==
    /\ NoCrashPending
    /\ txPhase[t] \in {"Monitoring", "Degraded", "RollingBackRuntime"}
    /\ TargetNeedsRuntimeObservation(t, r)
    /\ LET nextCluster ==
            IF txPhase[t] = "RollingBackRuntime"
            THEN IF txOpKind[t][r] = "Create" THEN "Deleted" ELSE "Running"
            ELSE IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Running"
           nextLive == desiredIP[r]
           updatedClusterMap == [clusterState EXCEPT ![r] = nextCluster]
           updatedLiveMap == [liveIP EXCEPT ![r] = nextLive]
           convergedRollbackTargets ==
            IF txPhase[t] = "RollingBackRuntime"
            THEN {x \in txTargets[t] :
                    /\ updatedLiveMap[x] = desiredIP[x]
                    /\ updatedClusterMap[x] = (IF txOpKind[t][x] = "Create" THEN "Deleted" ELSE "Running")}
            ELSE {}
           retiredOnRollback ==
            IF txPhase[t] = "RollingBackRuntime"
            THEN {ip \in IPs :
                    \E x \in convergedRollbackTargets :
                        /\ ipLock[ip] = x
                        /\ ip # desiredIP[x]
                        /\ ip # updatedLiveMap[x]
                        /\ ~NonSupersededActiveHoldOnRes({t}, x, ip)}
            ELSE {}
           heldByOverlap == retiredOnRollback \cap {overlapHoldIP}
           freedIPs == retiredOnRollback \ {overlapHoldIP}
           transferredToPreCommit(u) ==
            IF txPhase[t] = "RollingBackRuntime"
            THEN {ip \in IPs :
                    \E x \in convergedRollbackTargets :
                        /\ ipLock[ip] = x
                        /\ ip # desiredIP[x]
                        /\ ip # updatedLiveMap[x]
                        /\ ip # overlapHoldIP
                        /\ ~NonSupersededActiveHoldOnRes({t, u}, x, ip)
                        /\ ((txPhase[u] = "Locking" /\ x \notin txLockCursor[u]) \/ txPhase[u] \in {"DryRun", "LeaseHeld"})
                        /\ x \in txTargets[u]
                        /\ txReqIP[u][x] = ip}
            ELSE {}
           allTransferred == UNION {transferredToPreCommit(u) : u \in TxIDs \ {t}}
           observedClaimedOnRollback ==
            IF txPhase[t] = "RollingBackRuntime" /\ txReqIP[t][r] \in IPs
            THEN {txReqIP[t][r]}
            ELSE {}
           remainingClaimed == txClaimedIPs[t] \ (observedClaimedOnRollback \cup retiredOnRollback \cup allTransferred)
           allRolledBackDone ==
            /\ remainingClaimed = {}
            /\ convergedRollbackTargets = txTargets[t]
       IN
       /\ clusterState' = updatedClusterMap
       /\ liveIP' = updatedLiveMap
       /\ ipLock' = [ip \in IPs |-> IF ip \in freedIPs THEN "Free" ELSE ipLock[ip]]
       /\ deferredReleaseIP' = deferredReleaseIP \cup heldByOverlap
       /\ txClaimedIPs' = [u \in TxIDs |->
            IF u = t THEN remainingClaimed ELSE txClaimedIPs[u] \cup transferredToPreCommit(u)]
       /\ txPhase' = [txPhase EXCEPT ![t] =
            IF txPhase[t] = "RollingBackRuntime" /\ allRolledBackDone THEN "Reverted" ELSE txPhase[t]]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, gitLease, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, overlapProbeUsed>>

BatchTransientDegraded(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Monitoring"
    /\ \E r \in txTargets[t] :
        /\ resourceLastRev[r] = txCommitRev[t]
        /\ (\/ (txOpKind[t][r] = "Delete" /\ clusterState[r] = "Deleting")
            \/ txOpKind[t][r] \in {"Create", "Update"})
    /\ txPhase' = [txPhase EXCEPT ![t] = "Degraded"]
    /\ clusterState' = [r \in Resources |->
        IF r \in txTargets[t] /\ resourceLastRev[r] = txCommitRev[t]
        THEN IF txOpKind[t][r] = "Delete"
             THEN clusterState[r]
             ELSE "Degraded"
        ELSE clusterState[r]]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

SupersedeDegradedTargetOutOfBand(t, r) ==
    /\ NoCrashPending
    /\ MaxSpec >= 2
    /\ crashUsed = FALSE
    /\ gitLease = "Free"
    /\ txPhase[t] = "Degraded"
    /\ txCommitRev[t] = 1
    /\ r \in txTargets[t]
    /\ txOpKind[t][r] \in {"Create", "Update"}
    /\ clusterState[r] = "Running"
    /\ liveIP[r] = desiredIP[r]
    /\ (prevIP[t][r] = "None" \/ prevIP[t][r] = desiredIP[r])
    /\ \A x \in txTargets[t] : resourceLastRev[x] = txCommitRev[t]
    /\ treeRev + 1 + ActiveRollbackReserves(t) <= MaxRevs
    /\ LET nextRev == treeRev + 1
           newSpec == IF committedSpec[r] = 1 THEN 2 ELSE 1
           nextSnap == [snapState[treeRev] EXCEPT ![r] = [present |-> TRUE, ip |-> desiredIP[r], spec |-> newSpec]]
       IN
       /\ crashUsed' = TRUE
       /\ treeRev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ committedSpec' = [committedSpec EXCEPT ![r] = newSpec]
       /\ resourceLastRev' = [resourceLastRev EXCEPT ![r] = nextRev]
       /\ snapState' = [snapState EXCEPT ![nextRev] = nextSnap]
       /\ firstSnapState' = [firstSnapState EXCEPT ![nextRev] =
            IF ~snapRecorded[nextRev] THEN nextSnap ELSE firstSnapState[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, prevSpec, prevIP, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

AcquireOverlappingPriorIPHold(t, r) ==
    /\ NoCrashPending
    /\ overlapProbeUsed = FALSE
    /\ overlapHoldIP = "None"
    /\ txPhase[t] \in {"Monitoring", "Degraded"}
    /\ r \in txTargets[t]
    /\ ~\E o \in TxIDs \ {t} :
        /\ r \in txTargets[o]
        /\ (\/ (txPhase[o] = "Locking" /\ r \notin txLockCursor[o])
            \/ txPhase[o] \in {"DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Degraded", "Restoring", "RollingBackRuntime", "RollbackConflict"})
    /\ txOpKind[t][r] = "Update"
    /\ prevIP[t][r] \in IPs
    /\ prevIP[t][r] # desiredIP[r]
    /\ ipLock[prevIP[t][r]] = r
    /\ resourceLastRev[r] = txCommitRev[t]
    /\ overlapProbeUsed' = TRUE
    /\ overlapHoldRes' = r
    /\ overlapHoldIP' = prevIP[t][r]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, deferredReleaseIP>>

BatchReconcileSucceeds(t) ==
    /\ NoCrashPending
    /\ txPhase[t] \in {"Monitoring", "Degraded"}
    /\ \A r \in txTargets[t] :
        resourceLastRev[r] = txCommitRev[t] =>
            /\ liveIP[r] = desiredIP[r]
            /\ clusterState[r] = (IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Running")
    /\ LET ownRetiredIPs == {ip \in IPs :
            \E r \in txTargets[t] :
                /\ resourceLastRev[r] = txCommitRev[t]
                /\ ipLock[ip] = r
                /\ prevIP[t][r] = ip
                /\ ip # desiredIP[r]
                /\ ip # liveIP[r]
                /\ ~NonSupersededActiveHoldOnRes({t}, r, ip)}
           supersededRetiredIPs == {ip \in IPs :
            \E r \in txTargets[t] :
                /\ ipLock[ip] = r
                /\ ip # desiredIP[r]
                /\ ip # liveIP[r]
                /\ ~NonSupersededActiveHoldOnRes({t}, r, ip)
                /\ (\/ (resourceLastRev[r] = txCommitRev[t] /\
                        \E o \in TxIDs \ {t} :
                            /\ txCommitRev[o] > 0
                            /\ txCommitRev[o] < txCommitRev[t])
                    \/ resourceLastRev[r] > txCommitRev[t])}
           retiredIPs == ownRetiredIPs \cup supersededRetiredIPs
           heldRetired == retiredIPs \cap {overlapHoldIP}
           immediateFree == retiredIPs \ {overlapHoldIP}
           transferredToPreCommit(u) == {ip \in IPs :
            \E r \in txTargets[t] :
                /\ ipLock[ip] = r
                /\ ip # desiredIP[r]
                /\ ip # liveIP[r]
                /\ ip # overlapHoldIP
                /\ ~NonSupersededActiveHoldOnRes({t, u}, r, ip)
                /\ ((txPhase[u] = "Locking" /\ r \notin txLockCursor[u]) \/ txPhase[u] \in {"DryRun", "LeaseHeld"})
                /\ r \in txTargets[u]
                /\ txReqIP[u][r] = ip}
       IN
       /\ txPhase' = [txPhase EXCEPT ![t] = "Done"]
       /\ ipLock' = [ip \in IPs |-> IF ip \in immediateFree THEN "Free" ELSE ipLock[ip]]
       /\ deferredReleaseIP' = deferredReleaseIP \cup heldRetired
       /\ txClaimedIPs' = [u \in TxIDs |->
            IF u = t THEN {} ELSE txClaimedIPs[u] \cup transferredToPreCommit(u)]
       /\ prevSpec' = [prevSpec EXCEPT ![t] = EmptySpecMap]
       /\ prevIP' = [prevIP EXCEPT ![t] = EmptyIPMap]
       /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
       /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
       /\ txTargets' = [txTargets EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN {} ELSE @]
       /\ txOpKind' = [txOpKind EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN EmptyOpMap ELSE @]
       /\ txReqIP' = [txReqIP EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN EmptyIPMap ELSE @]
       /\ txReqSpec' = [txReqSpec EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN EmptySpecMap ELSE @]
       /\ txOrigin' = [txOrigin EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN "None" ELSE @]
       /\ txMode' = [txMode EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN "NONE" ELSE @]
       /\ txActor' = [txActor EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN "None" ELSE @]
       /\ txTenant' = [txTenant EXCEPT ![t] = IF ghostDraftID[t] = "None" THEN "None" ELSE @]
    /\ UNCHANGED <<autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, txExpectedHead, txCommitRev, rollbackCommitRev, txLockCursor, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, overlapProbeUsed>>

AbortOverlappingPriorIPHold ==
    /\ NoCrashPending
    /\ overlapHoldIP # "None"
    /\ LET ip == overlapHoldIP
           r == overlapHoldRes
           stillHeldByTx == NonSupersededActiveHoldOnRes({}, r, ip)
       IN
       /\ overlapHoldRes' = "None"
       /\ overlapHoldIP' = "None"
       /\ deferredReleaseIP' = deferredReleaseIP \ {ip}
       /\ ipLock' =
            IF ip \in deferredReleaseIP /\ ~stillHeldByTx /\ liveIP[r] # ip /\ desiredIP[r] # ip /\ ipLock[ip] = r
            THEN [ipLock EXCEPT ![ip] = "Free"]
            ELSE ipLock
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapProbeUsed>>

BatchFatalFailureTriggersRevert(t) ==
    /\ NoCrashPending
    /\ txPhase[t] \in {"Monitoring", "Degraded"}
    /\ txPhase' = [txPhase EXCEPT ![t] = "Restoring"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, resourceLastRev, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, deferredReleaseIP, overlapProbeUsed>>

CompleteBatchRollback(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Restoring"
    /\ gitLease = "Free"
    /\ IF \A r \in txTargets[t] : resourceLastRev[r] = txCommitRev[t]
       THEN /\ treeRev < MaxRevs
            /\ LET nextRev == treeRev + 1
                   restoredSpec == [r \in Resources |->
                        IF r \in txTargets[t]
                        THEN IF txOpKind[t][r] = "Create" THEN 0 ELSE prevSpec[t][r]
                        ELSE committedSpec[r]]
                   restoredDesiredIP == [r \in Resources |->
                        IF r \in txTargets[t]
                        THEN IF txOpKind[t][r] = "Create" THEN "None" ELSE prevIP[t][r]
                        ELSE desiredIP[r]]
                   nextLastRev == [r \in Resources |->
                        IF r \in txTargets[t] THEN nextRev ELSE resourceLastRev[r]]
                   nextSnap == [r \in Resources |->
                        IF r \in txTargets[t]
                        THEN IF txOpKind[t][r] = "Create"
                             THEN [present |-> FALSE, ip |-> "None", spec |-> 0]
                             ELSE [present |-> TRUE, ip |-> prevIP[t][r], spec |-> prevSpec[t][r]]
                        ELSE snapState[treeRev][r]]
                   nextCluster == [r \in Resources |->
                        IF r \in txTargets[t]
                        THEN CASE txOpKind[t][r] = "Create" ->
                                    IF liveIP[r] = "None" THEN "Absent" ELSE "Deleting"
                               [] txOpKind[t][r] = "Delete" ->
                                    IF liveIP[r] = "None" THEN "Provisioning" ELSE "Running"
                               [] OTHER ->
                                    IF clusterState[r] = "Degraded" THEN "Degraded"
                                    ELSE IF liveIP[r] = "None" THEN "Provisioning"
                                    ELSE "Running"
                        ELSE clusterState[r]]
                   allConverged ==
                        /\ txClaimedIPs[t] = {}
                        /\ \A r \in txTargets[t] :
                            /\ liveIP[r] = restoredDesiredIP[r]
                            /\ nextCluster[r] = (IF txOpKind[t][r] = "Create" THEN "Deleted" ELSE "Running")
                   retiredOnImmediateRevert ==
                        IF allConverged
                        THEN {ip \in IPs :
                                \E r \in txTargets[t] :
                                    /\ ipLock[ip] = r
                                    /\ ip # restoredDesiredIP[r]
                                    /\ ip # liveIP[r]
                                    /\ ~NonSupersededActiveHoldOnRes({t}, r, ip)}
                        ELSE {}
                   heldByOverlap == retiredOnImmediateRevert \cap {overlapHoldIP}
                   freedIPs == retiredOnImmediateRevert \ {overlapHoldIP}
                   transferredToPreCommit(u) ==
                        IF allConverged
                        THEN {ip \in IPs :
                                \E r \in txTargets[t] :
                                    /\ ipLock[ip] = r
                                    /\ ip # restoredDesiredIP[r]
                                    /\ ip # liveIP[r]
                                    /\ ip # overlapHoldIP
                                    /\ ~NonSupersededActiveHoldOnRes({t, u}, r, ip)
                                    /\ ((txPhase[u] = "Locking" /\ r \notin txLockCursor[u]) \/ txPhase[u] \in {"DryRun", "LeaseHeld"})
                                    /\ r \in txTargets[u]
                                    /\ txReqIP[u][r] = ip}
                        ELSE {}
               IN
               /\ treeRev' = nextRev
               /\ commitCount' = commitCount + 1
               /\ rollbackCommitRev' = [rollbackCommitRev EXCEPT ![t] = nextRev]
               /\ resourceLastRev' = nextLastRev
               /\ desiredIP' = restoredDesiredIP
               /\ committedSpec' = restoredSpec
               /\ clusterState' = nextCluster
               /\ snapState' = [snapState EXCEPT ![nextRev] = nextSnap]
               /\ firstSnapState' = [firstSnapState EXCEPT ![nextRev] =
                    IF ~snapRecorded[nextRev] THEN nextSnap ELSE firstSnapState[nextRev]]
               /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
               /\ ipLock' = [ip \in IPs |-> IF ip \in freedIPs THEN "Free" ELSE ipLock[ip]]
               /\ deferredReleaseIP' = deferredReleaseIP \cup heldByOverlap
               /\ txClaimedIPs' = [u \in TxIDs |->
                    IF u = t THEN txClaimedIPs[t] ELSE txClaimedIPs[u] \cup transferredToPreCommit(u)]
               /\ txPhase' = [txPhase EXCEPT ![t] = IF allConverged THEN "Reverted" ELSE "RollingBackRuntime"]
       ELSE /\ txPhase' = [txPhase EXCEPT ![t] = "RollbackConflict"]
            /\ UNCHANGED <<treeRev, commitCount, rollbackCommitRev, resourceLastRev, desiredIP, committedSpec, clusterState, snapState, firstSnapState, snapRecorded, ipLock, deferredReleaseIP, txClaimedIPs>>
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostBoundReqSpec, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txReqSpec, txLockCursor, gitLease, liveIP, prevSpec, prevIP, crashUsed, handoffCompetingClaimChecked, overlapHoldRes, overlapHoldIP, overlapProbeUsed>>

TerminalStutter ==
    /\ gitLease = "Free"
    /\ overlapHoldIP = "None"
    /\ \A t \in TxIDs :
        txPhase[t] \in {"Idle", "Done", "Degraded", "RollbackConflict", "Aborted", "RejectedStaleHead", "RejectedGhostPolicy", "Reverted"}
    /\ UNCHANGED vars

Next ==
    \/ \E r \in Resources, ip \in IPs, sp \in Specs :
        SeedRunningWorkload(r, ip, sp)
    \/ \E t \in TxIDs, p \in UserCandidatePlans :
        StageUserCart(t, p.targets, p.opMap, p.ipMap, p.specMap)
    \/ \E t \in TxIDs, p \in UserCandidatePlans :
        CompileJevGhostIntent(t, p.targets, p.opMap, p.ipMap, p.specMap)
    \/ \E t \in TxIDs, p \in GhostCandidatePlans :
        EditDraftCart(t, p.targets, p.opMap, p.ipMap, p.specMap)
    \/ \E t \in TxIDs, r \in Resources, choice \in SingleResChoices :
        StartImmediateSingleOp(t, r, choice[1], choice[2], choice[3])
    \/ \E t \in TxIDs, v \in GhostViolations :
        AttemptInvalidGhostCommit(t, v)
    \/ \E t \in TxIDs, otherRes \in Resources, ip \in IPs :
        AttemptCompetingIPClaimDuringHandoff(t, otherRes, ip)
    \/ \E t \in TxIDs, r \in Resources :
        \/ AcquireNextOpLock(t, r)
        \/ AbortOnLockOrPreFlightConflict(t, r)
        \/ ObservePriorPodDeleteDuringHandoff(t, r)
        \/ ObserveNicCutoverOrStop(t, r)
        \/ AcquireOverlappingPriorIPHold(t, r)
        \/ SupersedeDegradedTargetOutOfBand(t, r)
    \/ \E t \in TxIDs :
        \/ ValidateGhostBlueprint(t)
        \/ RevalidateGhostDraft(t)
        \/ ValidateUserStagedCart(t)
        \/ RejectDraftGhostCommitWithoutID(t)
        \/ RetryIssuedGhostDraft(t)
        \/ ConfirmGhostAndBeginCommit(t)
        \/ SubmitValidatedStagedCart(t)
        \/ SubmitLegacyStagedCart(t)
        \/ DiscardDraft(t)
        \/ FailStage2DryRun(t)
        \/ AcquireGitLease(t)
        \/ RejectStaleHeadUnderLease(t)
        \/ AbortGitCommitFailure(t)
        \/ CommitBatchUnderLease(t)
        \/ RegisterBatchWatchdog(t)
        \/ PostCommitCrashBeforeWatchdog(t)
        \/ PostCommitCrashRecover(t)
        \/ BatchTransientDegraded(t)
        \/ BatchReconcileSucceeds(t)
        \/ BatchFatalFailureTriggersRevert(t)
        \/ CompleteBatchRollback(t)
    \/ PostSettleRestartRecover
    \/ AbortOverlappingPriorIPHold
    \/ ExpireGhostDraft
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ txOrigin \in [TxIDs -> Origins]
    /\ txMode \in [TxIDs -> Modes]
    /\ txActor \in [TxIDs -> Actors]
    /\ txPhase \in [TxIDs -> Phases]
    /\ txTenant \in [TxIDs -> {"None", "prod-core"}]
    /\ autoCommit \in [TxIDs -> BOOLEAN]
    /\ txSourceGhostID \in [TxIDs -> {"None", "gd1"}]
    /\ ghostDraftID \in [TxIDs -> {"None", "gd1"}]
    /\ ghostConfirmed \in [TxIDs -> BOOLEAN]
    /\ ghostStatus \in GhostStatuses
    /\ ghostOwnerActor \in {"None", "alice"}
    /\ ghostBoundTenant \in {"None", "prod-core"}
    /\ ghostDryRunPassed \in BOOLEAN
    /\ ghostExpectedHead \in (-1)..MaxRevs
    /\ ghostBoundTargets \in SUBSET Resources
    /\ ghostBoundOpKind \in [Resources -> OpKinds]
    /\ ghostBoundReqIP \in [Resources -> IPs \cup {"None"}]
    /\ ghostBoundReqSpec \in [Resources -> 0..MaxSpec]
    /\ ghostRejectObserved \in BOOLEAN
    /\ stagedValidated \in [TxIDs -> BOOLEAN]
    /\ txExpectedHead \in [TxIDs -> (-1)..MaxRevs]
    /\ txCommitRev \in [TxIDs -> 0..MaxRevs]
    /\ rollbackCommitRev \in [TxIDs -> 0..MaxRevs]
    /\ txEdited \in [TxIDs -> BOOLEAN]
    /\ txTargets \in [TxIDs -> SUBSET Resources]
    /\ txOpKind \in [TxIDs -> [Resources -> OpKinds]]
    /\ txReqIP \in [TxIDs -> [Resources -> IPs \cup {"None"}]]
    /\ txReqSpec \in [TxIDs -> [Resources -> 0..MaxSpec]]
    /\ txLockCursor \in [TxIDs -> SUBSET Resources]
    /\ txClaimedIPs \in [TxIDs -> SUBSET IPs]
    /\ gitLease \in TxIDs \cup {"Free"}
    /\ ipLock \in [IPs -> Resources \cup {"Free"}]
    /\ clusterState \in [Resources -> ClusterStates]
    /\ liveIP \in [Resources -> IPs \cup {"None"}]
    /\ desiredIP \in [Resources -> IPs \cup {"None"}]
    /\ committedSpec \in [Resources -> 0..MaxSpec]
    /\ resourceLastRev \in [Resources -> 0..MaxRevs]
    /\ prevSpec \in [TxIDs -> [Resources -> 0..MaxSpec]]
    /\ prevIP \in [TxIDs -> [Resources -> IPs \cup {"None"}]]
    /\ treeRev \in 0..MaxRevs
    /\ commitCount \in 0..MaxRevs
    /\ snapState \in [0..MaxRevs -> SnapShapes]
    /\ firstSnapState \in [0..MaxRevs -> SnapShapes]
    /\ snapRecorded \in [0..MaxRevs -> BOOLEAN]
    /\ crashUsed \in BOOLEAN
    /\ handoffCompetingClaimChecked \in BOOLEAN
    /\ overlapHoldRes \in Resources \cup {"None"}
    /\ overlapHoldIP \in IPs \cup {"None"}
    /\ deferredReleaseIP \in SUBSET IPs
    /\ overlapProbeUsed \in BOOLEAN

GhostNeverAutoCommits ==
    \A t \in TxIDs :
        (txOrigin[t] = "JevGhost" /\ txPhase[t] # "RejectedGhostPolicy") =>
            /\ autoCommit[t] = FALSE
            /\ txMode[t] = "STAGED"
            /\ txSourceGhostID[t] = "gd1"
            /\ ghostDraftID[t] = "gd1"
            /\ txActor[t] = ghostOwnerActor
            /\ ghostOwnerActor # "None"
            /\ ghostBoundTenant = txTenant[t]
            /\ (txPhase[t] = "Drafting" => txClaimedIPs[t] = {} /\ gitLease # t)

GhostRequiresDryRunAndConfirm ==
    \A t \in TxIDs :
        ((txOrigin[t] = "JevGhost" \/ txSourceGhostID[t] # "None" \/ ghostDraftID[t] # "None") /\
         txPhase[t] \notin {"Idle", "Drafting", "Aborted", "RejectedStaleHead", "RejectedGhostPolicy"}) =>
            /\ txOrigin[t] = "JevGhost"
            /\ txMode[t] = "STAGED"
            /\ txSourceGhostID[t] = "gd1"
            /\ ghostDraftID[t] = "gd1"
            /\ txActor[t] = ghostOwnerActor
            /\ ghostOwnerActor # "None"
            /\ ghostBoundTenant = txTenant[t]
            /\ ghostDryRunPassed = TRUE
            /\ ghostConfirmed[t] = TRUE
            /\ ghostBoundTargets = txTargets[t]
            /\ ghostBoundOpKind = txOpKind[t]
            /\ ghostBoundReqIP = txReqIP[t]
            /\ ghostBoundReqSpec = txReqSpec[t]
            /\ txExpectedHead[t] = ghostExpectedHead
            /\ txExpectedHead[t] >= 0

GhostEditInvalidatesDryRun ==
    \A t \in TxIDs :
        (txOrigin[t] = "JevGhost" /\ txPhase[t] = "Drafting" /\
         (ghostBoundTargets # txTargets[t] \/ ghostBoundOpKind # txOpKind[t] \/
          ghostBoundReqIP # txReqIP[t] \/ ghostBoundReqSpec # txReqSpec[t])) =>
            /\ txSourceGhostID[t] = "gd1"
            /\ ghostDryRunPassed = FALSE
            /\ ghostConfirmed[t] = FALSE
            /\ txExpectedHead[t] = -1

GhostConsumedOnlyOnCommit ==
    /\ (ghostStatus = "Consumed") <=>
        (\E t \in TxIDs : ghostDraftID[t] = "gd1" /\ txCommitRev[t] > 0)
    /\ (ghostStatus = "InFlight") <=>
        (\E t \in TxIDs : ghostDraftID[t] = "gd1" /\ txPhase[t] \in {"Locking", "DryRun", "LeaseHeld"})
    /\ \A t1, t2 \in TxIDs :
        (t1 # t2 /\ ghostDraftID[t1] = "gd1" /\ ghostDraftID[t2] = "gd1" /\ txCommitRev[t1] > 0) =>
            txCommitRev[t2] = 0

NoDuplicateLiveIP ==
    /\ \A ip \in IPs :
        ipLock[ip] = "Free" \/ (\E r \in Resources : ipLock[ip] = r)
    /\ \A r \in Resources :
        clusterState[r] \in {"Running", "Deleting"} =>
            /\ liveIP[r] \in IPs
            /\ ipLock[liveIP[r]] = r
    /\ \A r \in Resources :
        clusterState[r] = "Degraded" =>
            /\ desiredIP[r] \in IPs
            /\ ipLock[desiredIP[r]] = r
            /\ (liveIP[r] # "None" => (liveIP[r] \in IPs /\ ipLock[liveIP[r]] = r))
    /\ \A r \in Resources :
        clusterState[r] = "Provisioning" =>
            /\ desiredIP[r] \in IPs
            /\ ipLock[desiredIP[r]] = r
    /\ \A r \in Resources :
        liveIP[r] # "None" =>
            /\ liveIP[r] \in IPs
            /\ ipLock[liveIP[r]] = r
    /\ \A r1, r2 \in Resources :
        (r1 # r2 /\ liveIP[r1] # "None" /\ liveIP[r2] # "None") =>
            liveIP[r1] # liveIP[r2]
    /\ \A r1, r2 \in Resources :
        (r1 # r2 /\ liveIP[r1] # "None" /\ desiredIP[r2] # "None") =>
            liveIP[r1] # desiredIP[r2]
    /\ \A r1, r2 \in Resources :
        (r1 # r2 /\ desiredIP[r1] # "None" /\ desiredIP[r2] # "None") =>
            desiredIP[r1] # desiredIP[r2]
    /\ \A t \in TxIDs, r \in Resources :
        (txPhase[t] \in {"CommittedUnwatched", "CrashedUnwatched"} /\ r \in txTargets[t]) =>
            /\ (txReqIP[t][r] \in IPs => ipLock[txReqIP[t][r]] = r)
            /\ (prevIP[t][r] \in IPs => ipLock[prevIP[t][r]] = r)
    /\ \A t \in TxIDs, r \in Resources :
        (txPhase[t] \in CommittedInFlightPhases /\ r \in txTargets[t] /\ resourceLastRev[r] = txCommitRev[t]) =>
            /\ (txOpKind[t][r] \in {"Create", "Update"} =>
                    /\ desiredIP[r] \in IPs
                    /\ ipLock[desiredIP[r]] = r)
            /\ (prevIP[t][r] \in IPs =>
                    ipLock[prevIP[t][r]] = r)
    /\ (overlapHoldIP # "None" =>
            /\ overlapHoldRes \in Resources
            /\ ipLock[overlapHoldIP] = overlapHoldRes)

GitLeaseExclusiveWriter ==
    \A t \in TxIDs :
        (gitLease = t) <=> (txPhase[t] = "LeaseHeld")

NoLockLeakOnAbort ==
    /\ \A t \in TxIDs :
        txPhase[t] \in {"Idle", "Drafting", "Aborted", "RejectedStaleHead", "RejectedGhostPolicy", "Done", "Reverted"} =>
            /\ txClaimedIPs[t] = {}
            /\ gitLease # t
    /\ \A t \in TxIDs :
        txPhase[t] \in {"Degraded", "RollbackConflict"} => gitLease # t

ExpectedHeadEnforced ==
    \A t \in TxIDs :
        /\ (txPhase[t] \in CommittedInFlightPhases => txExpectedHead[t] >= 0)
        /\ (txCommitRev[t] > 0 =>
                /\ txExpectedHead[t] >= 0
                /\ txCommitRev[t] = txExpectedHead[t] + 1)

HistoricalSnapshotsImmutable ==
    /\ treeRev = commitCount
    /\ \A k \in 0..treeRev :
        /\ snapRecorded[k] = TRUE
        /\ snapState[k] = firstSnapState[k]

UpdateNeverDeletesRunningVM ==
    \A t \in TxIDs, r \in Resources :
        (r \in txTargets[t] /\ txOpKind[t][r] = "Update" /\
         (\/ (txPhase[t] = "Locking" /\ r \notin txLockCursor[t])
          \/ txPhase[t] \in {"DryRun", "LeaseHeld", "RollingBackRuntime"}
          \/ (txPhase[t] \in {"CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Degraded", "Restoring", "RollbackConflict", "Reverted"} /\
              ~\E k \in (txCommitRev[t] + 1)..treeRev : snapState[k][r].present = FALSE))) =>
            clusterState[r] # "Deleted"

BatchRollbackAtomicity ==
    /\ \A t \in TxIDs :
        txPhase[t] = "RollbackConflict" => rollbackCommitRev[t] = 0
    /\ \A t \in TxIDs :
        (txPhase[t] \in {"RollingBackRuntime", "Reverted"} \/ rollbackCommitRev[t] > 0) =>
            LET k == rollbackCommitRev[t] IN
            /\ k > 0
            /\ k <= treeRev
            /\ \A r \in txTargets[t] :
                /\ snapState[k - 1][r] = snapState[txCommitRev[t]][r]
                /\ IF txOpKind[t][r] = "Create"
                   THEN snapState[k][r] = [present |-> FALSE, ip |-> "None", spec |-> 0]
                   ELSE snapState[k][r] = [present |-> TRUE, ip |-> prevIP[t][r], spec |-> prevSpec[t][r]]
            /\ \A other \in Resources \ txTargets[t] :
                snapState[k][other] = snapState[k - 1][other]

LockReleasedOnTerminalState ==
    /\ (overlapHoldIP = "None" => deferredReleaseIP = {})
    /\ \A r \in Resources :
        (clusterState[r] \in {"Absent", "Deleted"} /\ ~ResourceHasNonSupersededUnsettledTx(r) /\ overlapHoldRes # r) =>
            /\ liveIP[r] = "None"
            /\ desiredIP[r] = "None"
            /\ \A ip \in IPs : ipLock[ip] # r
    /\ \A r \in Resources :
        (clusterState[r] = "Running" /\ ~ResourceHasNonSupersededUnsettledTx(r) /\ overlapHoldRes # r) =>
            /\ liveIP[r] = desiredIP[r]
            /\ liveIP[r] \in IPs
            /\ \A ip \in IPs : (ipLock[ip] = r <=> ip = liveIP[r])


ThreeTxPartialSettleBound ==
    /\ ghostStatus = "None"
    /\ ~ghostRejectObserved
    /\ overlapHoldIP = "None"
    /\ ~handoffCompetingClaimChecked
    /\ Cardinality({t \in TxIDs : txPhase[t] \in {"Drafting", "Locking", "DryRun", "LeaseHeld"}}) <= 1
    /\ \A t \in TxIDs :
        txOrigin[t] = "UserStaged" => Cardinality(txTargets[t]) > 1

====
