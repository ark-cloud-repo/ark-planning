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
    ghostRejectObserved,
    stagedValidated,
    txExpectedHead,
    txCommitRev,
    rollbackCommitRev,
    txEdited,
    txTargets,
    txOpKind,
    txReqIP,
    txLockCursor,
    txClaimedIPs,
    gitLease,
    ipLock,
    clusterState,
    liveIP,
    desiredIP,
    committedSpec,
    prevSpec,
    prevIP,
    treeRev,
    commitCount,
    snapState,
    firstSnapState,
    snapRecorded,
    crashUsed

vars == <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

Origins == {"None", "UserImmediate", "UserStaged", "JevGhost"}
Modes == {"NONE", "IMMEDIATE", "STAGED"}
Actors == {"None", "alice", "bob"}
GhostStatuses == {"None", "Issued", "InFlight", "Consumed", "Expired"}
GhostViolations == {"MissingGhostID", "WrongActor", "WrongMode", "Unconfirmed", "Expired", "ReplayOrInFlight"}
Phases == {
    "Idle", "Drafting", "Locking", "DryRun", "LeaseHeld",
    "CommittedUnwatched", "CrashedUnwatched", "Monitoring",
    "Done", "Degraded", "Restoring", "RollingBackRuntime",
    "Aborted", "RejectedStaleHead", "RejectedGhostPolicy", "Reverted"
}
OpKinds == {"None", "Create", "Update", "Delete"}
ClusterStates == {"Absent", "Provisioning", "Running", "Deleting", "Degraded", "Deleted"}

EmptySnap == [r \in Resources |-> [present |-> FALSE, ip |-> "None", spec |-> 0]]

SingleResChoices ==
    ({<<"Create", ip>> : ip \in IPs})
    \cup ({<<"Update", ip>> : ip \in IPs})
    \cup {<<"Delete", "None">>}

CandidatePlans ==
    { [ targets |-> {r \in Resources : choice[r][1] # "None"},
        opMap   |-> [r \in Resources |-> choice[r][1]],
        ipMap   |-> [r \in Resources |-> choice[r][2]] ] :
      choice \in { f \in [Resources -> SingleResChoices \cup {<<"None", "None">>}] :
                    /\ \E r \in Resources : f[r][1] # "None"
                    /\ \A r1, r2 \in Resources :
                        (r1 # r2 /\ f[r1][2] # "None" /\ f[r2][2] # "None") => f[r1][2] # f[r2][2] } }

SnapShapes == [Resources -> [present : BOOLEAN, ip : IPs \cup {"None"}, spec : 0..MaxSpec]]

CommittedInFlightPhases == {"CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Restoring"}

ResourceLockedByOtherTx(r, excludeTx) ==
    \E other \in TxIDs \ {excludeTx} :
        /\ r \in txTargets[other]
        /\ (\/ (txPhase[other] = "Locking" /\ r \notin txLockCursor[other])
            \/ txPhase[other] \in {"DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Degraded", "Restoring", "RollingBackRuntime"})

ActiveRollbackReserves(excludeTx) ==
    Cardinality({other \in TxIDs \ {excludeTx} : txPhase[other] \in CommittedInFlightPhases})

MatchesUnconsumedGhostDigest(targets, opMap, ipMap) ==
    /\ ghostStatus \in {"Issued", "InFlight", "Expired"}
    /\ targets = ghostBoundTargets
    /\ opMap = ghostBoundOpKind
    /\ ipMap = ghostBoundReqIP

RequiresGhostGate(t) ==
    \/ txOrigin[t] = "JevGhost"
    \/ txSourceGhostID[t] # "None"
    \/ ghostDraftID[t] # "None"
    \/ MatchesUnconsumedGhostDigest(txTargets[t], txOpKind[t], txReqIP[t])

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
    /\ ghostBoundOpKind = [r \in Resources |-> "None"]
    /\ ghostBoundReqIP = [r \in Resources |-> "None"]
    /\ ghostRejectObserved = FALSE
    /\ stagedValidated = [t \in TxIDs |-> FALSE]
    /\ txExpectedHead = [t \in TxIDs |-> -1]
    /\ txCommitRev = [t \in TxIDs |-> 0]
    /\ rollbackCommitRev = [t \in TxIDs |-> 0]
    /\ txEdited = [t \in TxIDs |-> FALSE]
    /\ txTargets = [t \in TxIDs |-> {}]
    /\ txOpKind = [t \in TxIDs |-> [r \in Resources |-> "None"]]
    /\ txReqIP = [t \in TxIDs |-> [r \in Resources |-> "None"]]
    /\ txLockCursor = [t \in TxIDs |-> {}]
    /\ txClaimedIPs = [t \in TxIDs |-> {}]
    /\ gitLease = "Free"
    /\ ipLock = [ip \in IPs |-> "Free"]
    /\ clusterState = [r \in Resources |-> "Absent"]
    /\ liveIP = [r \in Resources |-> "None"]
    /\ desiredIP = [r \in Resources |-> "None"]
    /\ committedSpec = [r \in Resources |-> 0]
    /\ prevSpec = [t \in TxIDs |-> [r \in Resources |-> 0]]
    /\ prevIP = [t \in TxIDs |-> [r \in Resources |-> "None"]]
    /\ treeRev = 0
    /\ commitCount = 0
    /\ snapState = [k \in 0..MaxRevs |-> EmptySnap]
    /\ firstSnapState = [k \in 0..MaxRevs |-> EmptySnap]
    /\ snapRecorded = [k \in 0..MaxRevs |-> (k = 0)]
    /\ crashUsed = FALSE

NoIntraBatchIPReuse(targets, opMap, ipMap) ==
    /\ \A r1, r2 \in targets :
        (r1 # r2 /\ ipMap[r1] # "None" /\ ipMap[r2] # "None") => ipMap[r1] # ipMap[r2]
    /\ \A r1 \in targets, r2 \in Resources :
        (r1 # r2 /\ ipMap[r1] # "None") =>
            /\ (liveIP[r2] # "None" => ipMap[r1] # liveIP[r2])
            /\ (desiredIP[r2] # "None" => ipMap[r1] # desiredIP[r2])

ValidOpPlan(targets, opMap, ipMap) ==
    /\ targets # {}
    /\ \A r \in Resources :
        IF r \in targets
        THEN /\ opMap[r] \in {"Create", "Update", "Delete"}
             /\ (opMap[r] = "Create" =>
                    /\ clusterState[r] \in {"Absent", "Deleted"}
                    /\ committedSpec[r] = 0
                    /\ liveIP[r] = "None"
                    /\ desiredIP[r] = "None"
                    /\ ipMap[r] \in IPs)
             /\ (opMap[r] = "Update" =>
                    /\ clusterState[r] = "Running"
                    /\ committedSpec[r] < MaxSpec
                    /\ liveIP[r] \in IPs
                    /\ desiredIP[r] = liveIP[r]
                    /\ ipMap[r] \in IPs)
             /\ (opMap[r] = "Delete" =>
                    /\ clusterState[r] = "Running"
                    /\ liveIP[r] \in IPs
                    /\ desiredIP[r] = liveIP[r]
                    /\ ipMap[r] = "None")
        ELSE /\ opMap[r] = "None"
             /\ ipMap[r] = "None"
    /\ NoIntraBatchIPReuse(targets, opMap, ipMap)

NoCrashPending ==
    ~\E t \in TxIDs : txPhase[t] = "CrashedUnwatched"

StageUserCart(t, targets, opMap, ipMap) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Idle"
    /\ treeRev + 2 <= MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap)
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
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

StartImmediateSingleOp(t, r, opKind, ip) ==
    LET targets == {r}
        opMap == [x \in Resources |-> IF x = r THEN opKind ELSE "None"]
        ipMap == [x \in Resources |-> IF x = r THEN ip ELSE "None"]
    IN
    /\ NoCrashPending
    /\ txPhase[t] = "Idle"
    /\ treeRev + 2 <= MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap)
    /\ ~MatchesUnconsumedGhostDigest(targets, opMap, ipMap)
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
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = targets]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

CompileJevGhostIntent(t, targets, opMap, ipMap) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Idle"
    /\ ghostStatus = "None"
    /\ treeRev + 2 <= MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap)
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
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ txCommitRev' = [txCommitRev EXCEPT ![t] = 0]
    /\ rollbackCommitRev' = [rollbackCommitRev EXCEPT ![t] = 0]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostRejectObserved, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

DryRunCheckPassesNow(t) ==
    /\ ValidOpPlan(txTargets[t], txOpKind[t], txReqIP[t])
    /\ \A r \in txTargets[t] :
        /\ (txOpKind[t][r] = "Create" => ipLock[txReqIP[t][r]] = "Free")
        /\ (txOpKind[t][r] = "Update" =>
                /\ ipLock[liveIP[r]] = r
                /\ (txReqIP[t][r] = liveIP[r] \/ ipLock[txReqIP[t][r]] = "Free"))
        /\ (txOpKind[t][r] = "Delete" => ipLock[liveIP[r]] = r)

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
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostRejectObserved, stagedValidated, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostRejectObserved, stagedValidated, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

ValidateUserStagedCart(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "UserStaged"
    /\ ~RequiresGhostGate(t)
    /\ stagedValidated[t] = FALSE
    /\ DryRunCheckPassesNow(t)
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = TRUE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

EditDraftCart(t, targets, opMap, ipMap) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txEdited[t] = FALSE
    /\ (\/ (txOrigin[t] = "JevGhost" /\ ghostStatus = "Issued" /\ ghostDryRunPassed = TRUE)
        \/ (txOrigin[t] = "UserStaged" /\ stagedValidated[t] = TRUE))
    /\ (targets # txTargets[t] \/ opMap # txOpKind[t] \/ ipMap # txReqIP[t])
    /\ ValidOpPlan(targets, opMap, ipMap)
    /\ txEdited' = [txEdited EXCEPT ![t] = TRUE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ ghostDryRunPassed' = IF txOrigin[t] = "JevGhost" THEN FALSE ELSE ghostDryRunPassed
    /\ ghostExpectedHead' = IF txOrigin[t] = "JevGhost" THEN -1 ELSE ghostExpectedHead
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, txCommitRev, rollbackCommitRev, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

ExpireGhostDraft ==
    /\ NoCrashPending
    /\ ghostStatus = "Issued"
    /\ ghostStatus' = "Expired"
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

RejectDraftGhostCommitWithoutID(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ RequiresGhostGate(t)
    /\ ghostRejectObserved = FALSE
    /\ ghostRejectObserved' = TRUE
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txPhase, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = ghostExpectedHead]
    /\ txCommitRev' = [txCommitRev EXCEPT ![t] = 0]
    /\ rollbackCommitRev' = [rollbackCommitRev EXCEPT ![t] = 0]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = ghostBoundTargets]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
    /\ txExpectedHead[t] = ghostExpectedHead
    /\ ghostExpectedHead >= 0
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = TRUE]
    /\ ghostRejectObserved' = FALSE
    /\ ghostStatus' = "InFlight"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = txTargets[t]]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

DiscardDraft(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ ghostRejectObserved' = IF txOrigin[t] = "JevGhost" THEN FALSE ELSE ghostRejectObserved
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

CanAcquireResourceOp(t, r) ==
    /\ ~ResourceLockedByOtherTx(r, t)
    /\ NoIntraBatchIPReuse(txTargets[t], txOpKind[t], txReqIP[t])
    /\ CASE txOpKind[t][r] = "Create" ->
                /\ clusterState[r] \in {"Absent", "Deleted"}
                /\ committedSpec[r] = 0
                /\ liveIP[r] = "None"
                /\ desiredIP[r] = "None"
                /\ ipLock[txReqIP[t][r]] = "Free"
         [] txOpKind[t][r] = "Update" ->
                /\ clusterState[r] = "Running"
                /\ committedSpec[r] < MaxSpec
                /\ liveIP[r] \in IPs
                /\ desiredIP[r] = liveIP[r]
                /\ ipLock[liveIP[r]] = r
                /\ (txReqIP[t][r] = liveIP[r] \/ ipLock[txReqIP[t][r]] = "Free")
         [] txOpKind[t][r] = "Delete" ->
                /\ clusterState[r] = "Running"
                /\ liveIP[r] \in IPs
                /\ desiredIP[r] = liveIP[r]
                /\ ipLock[liveIP[r]] = r
         [] OTHER -> FALSE

AcquireNextOpLock(t, r) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Locking"
    /\ r \in txLockCursor[t]
    /\ CanAcquireResourceOp(t, r)
    /\ IF txOpKind[t][r] = "Create" \/ (txOpKind[t][r] = "Update" /\ txReqIP[t][r] # liveIP[r])
       THEN LET ip == txReqIP[t][r] IN
            /\ ipLock' = [ipLock EXCEPT ![ip] = r]
            /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = @ \cup {ip}]
       ELSE UNCHANGED <<ipLock, txClaimedIPs>>
    /\ LET remaining == txLockCursor[t] \ {r} IN
       /\ txLockCursor' = [txLockCursor EXCEPT ![t] = remaining]
       /\ txPhase' = [txPhase EXCEPT ![t] = IF remaining = {} THEN "DryRun" ELSE "Locking"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, gitLease, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

AbortOnLockOrPreFlightConflict(t, r) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Locking"
    /\ r \in txLockCursor[t]
    /\ ~CanAcquireResourceOp(t, r)
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ ghostStatus' = IF ghostDraftID[t] = "gd1" /\ ghostStatus = "InFlight" THEN "Issued" ELSE ghostStatus
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, gitLease, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

FailStage2DryRun(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "DryRun"
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ ghostStatus' = IF ghostDraftID[t] = "gd1" /\ ghostStatus = "InFlight" THEN "Issued" ELSE ghostStatus
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

AcquireGitLease(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "DryRun"
    /\ gitLease = "Free"
    /\ gitLease' = t
    /\ txPhase' = [txPhase EXCEPT ![t] = "LeaseHeld"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

RejectStaleHeadUnderLease(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "LeaseHeld"
    /\ gitLease = t
    /\ treeRev # txExpectedHead[t]
    /\ gitLease' = "Free"
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ ghostStatus' = IF ghostDraftID[t] = "gd1" /\ ghostStatus = "InFlight" THEN "Issued" ELSE ghostStatus
    /\ txPhase' = [txPhase EXCEPT ![t] = "RejectedStaleHead"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
       ELSE /\ UNCHANGED ghostConfirmed
            /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

CommitBatchUnderLease(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "LeaseHeld"
    /\ gitLease = t
    /\ txExpectedHead[t] >= 0
    /\ treeRev = txExpectedHead[t]
    /\ (ghostDraftID[t] = "gd1" => ghostStatus = "InFlight")
    /\ treeRev + 2 + ActiveRollbackReserves(t) <= MaxRevs
    /\ LET nextRev == treeRev + 1
           nextSpec == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Delete" THEN 0 ELSE committedSpec[r] + 1
                ELSE committedSpec[r]]
           nextDesiredIP == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Delete" THEN "None" ELSE txReqIP[t][r]
                ELSE desiredIP[r]]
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
       /\ clusterState' = [r \in Resources |->
            IF r \in txTargets[t]
            THEN CASE txOpKind[t][r] = "Create" -> "Provisioning"
                   [] txOpKind[t][r] = "Delete" -> "Deleting"
                   [] OTHER -> "Running"
            ELSE clusterState[r]]
       /\ snapState' = [snapState EXCEPT ![nextRev] = nextSnap]
       /\ firstSnapState' = [firstSnapState EXCEPT ![nextRev] =
            IF ~snapRecorded[nextRev] THEN nextSnap ELSE firstSnapState[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
       /\ txPhase' = [txPhase EXCEPT ![t] = "CommittedUnwatched"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, ipLock, liveIP, crashUsed>>

RegisterBatchWatchdog(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "CommittedUnwatched"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Monitoring"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

PostCommitCrashBeforeWatchdog(t) ==
    /\ NoCrashPending
    /\ crashUsed = FALSE
    /\ gitLease = "Free"
    /\ txPhase[t] = "CommittedUnwatched"
    /\ LET uncommittedClaimed == UNION {txClaimedIPs[o] : o \in {x \in TxIDs \ {t} : txPhase[x] \in {"Locking", "DryRun"}}} IN
       /\ crashUsed' = TRUE
       /\ ipLock' = [ip \in IPs |-> IF ip \in uncommittedClaimed THEN "Free" ELSE ipLock[ip]]
       /\ txClaimedIPs' = [x \in TxIDs |->
            IF x # t /\ txPhase[x] \in {"Drafting", "Locking", "DryRun"} THEN {} ELSE txClaimedIPs[x]]
       /\ txLockCursor' = [x \in TxIDs |->
            IF x # t /\ txPhase[x] \in {"Drafting", "Locking", "DryRun"} THEN {} ELSE txLockCursor[x]]
       /\ ghostStatus' =
            IF \E x \in TxIDs \ {t} : txPhase[x] \in {"Locking", "DryRun"} /\ ghostDraftID[x] = "gd1" /\ ghostStatus = "InFlight"
            THEN "Issued"
            ELSE ghostStatus
       /\ txPhase' = [x \in TxIDs |->
            IF x = t THEN "CrashedUnwatched"
            ELSE IF txPhase[x] \in {"Drafting", "Locking", "DryRun"} THEN "Aborted"
            ELSE txPhase[x]]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, gitLease, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded>>

PostCommitCrashRecover(t) ==
    /\ txPhase[t] = "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Monitoring"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

TargetNeedsRuntimeObservation(t, r) ==
    /\ r \in txTargets[t]
    /\ (\/ (txPhase[t] \in {"Monitoring", "Degraded"} /\
            (\/ liveIP[r] # desiredIP[r]
             \/ clusterState[r] # (IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Running")))
        \/ (txPhase[t] = "RollingBackRuntime" /\
            (\/ liveIP[r] # desiredIP[r]
             \/ clusterState[r] # (IF txOpKind[t][r] = "Create" THEN "Deleted" ELSE "Running"))))

ObserveNicCutoverOrStop(t, r) ==
    /\ NoCrashPending
    /\ txPhase[t] \in {"Monitoring", "Degraded", "RollingBackRuntime"}
    /\ TargetNeedsRuntimeObservation(t, r)
    /\ LET nextCluster ==
            IF txPhase[t] = "RollingBackRuntime"
            THEN IF txOpKind[t][r] = "Create" THEN "Deleted" ELSE "Running"
            ELSE IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Running"
           nextLive == desiredIP[r]
           freedIPs ==
            IF txPhase[t] = "Degraded"
            THEN IF (txOpKind[t][r] = "Delete" /\ prevIP[t][r] \in IPs /\ ipLock[prevIP[t][r]] = r)
                 THEN {prevIP[t][r]}
                 ELSE IF (txOpKind[t][r] = "Update" /\ prevIP[t][r] \in IPs /\ prevIP[t][r] # desiredIP[r] /\ ipLock[prevIP[t][r]] = r)
                 THEN {prevIP[t][r]}
                 ELSE {}
            ELSE IF txPhase[t] = "RollingBackRuntime"
            THEN IF (txOpKind[t][r] \in {"Create", "Update"} /\ txReqIP[t][r] \in IPs /\ txReqIP[t][r] # desiredIP[r] /\ ipLock[txReqIP[t][r]] = r)
                 THEN {txReqIP[t][r]}
                 ELSE {}
            ELSE {}
           updatedClusterMap == [clusterState EXCEPT ![r] = nextCluster]
           updatedLiveMap == [liveIP EXCEPT ![r] = nextLive]
           allRolledBackDone ==
            \A x \in txTargets[t] :
                /\ updatedLiveMap[x] = desiredIP[x]
                /\ updatedClusterMap[x] = (IF txOpKind[t][x] = "Create" THEN "Deleted" ELSE "Running")
       IN
       /\ clusterState' = updatedClusterMap
       /\ liveIP' = updatedLiveMap
       /\ ipLock' = [ip \in IPs |-> IF ip \in freedIPs THEN "Free" ELSE ipLock[ip]]
       /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = @ \ freedIPs]
       /\ txPhase' = [txPhase EXCEPT ![t] =
            IF txPhase[t] = "RollingBackRuntime" /\ allRolledBackDone THEN "Reverted" ELSE txPhase[t]]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

BatchTransientDegraded(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Monitoring"
    /\ \E r \in txTargets[t] :
        \/ (txOpKind[t][r] = "Delete" /\ clusterState[r] = "Deleting")
        \/ txOpKind[t][r] \in {"Create", "Update"}
    /\ LET alreadyDetachedOldIPs == {ip \in IPs :
            \E r \in txTargets[t] :
                \/ (txOpKind[t][r] = "Delete" /\ clusterState[r] = "Deleted" /\ liveIP[r] = "None" /\ prevIP[t][r] = ip /\ ipLock[ip] = r)
                \/ (txOpKind[t][r] = "Update" /\ prevIP[t][r] = ip /\ prevIP[t][r] # desiredIP[r] /\ liveIP[r] = desiredIP[r] /\ ipLock[ip] = r)}
       IN
       /\ txPhase' = [txPhase EXCEPT ![t] = "Degraded"]
       /\ ipLock' = [ip \in IPs |-> IF ip \in alreadyDetachedOldIPs THEN "Free" ELSE ipLock[ip]]
       /\ liveIP' = [r \in Resources |->
            IF r \in txTargets[t] /\ txOpKind[t][r] = "Create" /\ liveIP[r] = "None"
            THEN desiredIP[r]
            ELSE liveIP[r]]
       /\ clusterState' = [r \in Resources |->
            IF r \in txTargets[t]
            THEN IF txOpKind[t][r] = "Delete"
                 THEN clusterState[r]
                 ELSE "Degraded"
            ELSE clusterState[r]]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

BatchReconcileSucceeds(t) ==
    /\ NoCrashPending
    /\ txPhase[t] \in {"Monitoring", "Degraded"}
    /\ \A r \in txTargets[t] :
        /\ liveIP[r] = desiredIP[r]
        /\ clusterState[r] = (IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Running")
    /\ LET retiredIPs == {ip \in IPs :
            \E r \in txTargets[t] :
                \/ (txOpKind[t][r] = "Delete" /\ prevIP[t][r] = ip /\ ipLock[ip] = r)
                \/ (txOpKind[t][r] = "Update" /\ prevIP[t][r] = ip /\ prevIP[t][r] # desiredIP[r] /\ ipLock[ip] = r)}
       IN
       /\ txPhase' = [txPhase EXCEPT ![t] = "Done"]
       /\ ipLock' = [ip \in IPs |-> IF ip \in retiredIPs THEN "Free" ELSE ipLock[ip]]
       /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

BatchFatalFailureTriggersRevert(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Monitoring"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Restoring"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, rollbackCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, desiredIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

CompleteBatchRollback(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Restoring"
    /\ gitLease = "Free"
    /\ treeRev < MaxRevs
    /\ LET nextRev == treeRev + 1
           restoredSpec == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Create" THEN 0 ELSE prevSpec[t][r]
                ELSE committedSpec[r]]
           restoredDesiredIP == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Create" THEN "None" ELSE prevIP[t][r]
                ELSE desiredIP[r]]
           nextSnap == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Create"
                     THEN [present |-> FALSE, ip |-> "None", spec |-> 0]
                     ELSE [present |-> TRUE, ip |-> prevIP[t][r], spec |-> prevSpec[t][r]]
                ELSE snapState[treeRev][r]]
           unusedClaimed == {ip \in txClaimedIPs[t] :
                ~\E r \in txTargets[t] : liveIP[r] = ip /\ restoredDesiredIP[r] # ip}
           nextCluster == [r \in Resources |->
                IF r \in txTargets[t]
                THEN CASE txOpKind[t][r] = "Create" ->
                            IF liveIP[r] = "None" THEN "Deleted" ELSE "Deleting"
                       [] txOpKind[t][r] = "Delete" ->
                            IF liveIP[r] = "None" THEN "Provisioning" ELSE "Running"
                       [] OTHER -> "Running"
                ELSE clusterState[r]]
           allConverged ==
                \A r \in txTargets[t] :
                    /\ liveIP[r] = restoredDesiredIP[r]
                    /\ nextCluster[r] = (IF txOpKind[t][r] = "Create" THEN "Deleted" ELSE "Running")
       IN
       /\ treeRev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ rollbackCommitRev' = [rollbackCommitRev EXCEPT ![t] = nextRev]
       /\ ipLock' = [ip \in IPs |-> IF ip \in unusedClaimed THEN "Free" ELSE ipLock[ip]]
       /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = @ \ unusedClaimed]
       /\ desiredIP' = restoredDesiredIP
       /\ committedSpec' = restoredSpec
       /\ clusterState' = nextCluster
       /\ snapState' = [snapState EXCEPT ![nextRev] = nextSnap]
       /\ firstSnapState' = [firstSnapState EXCEPT ![nextRev] =
            IF ~snapRecorded[nextRev] THEN nextSnap ELSE firstSnapState[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
       /\ txPhase' = [txPhase EXCEPT ![t] = IF allConverged THEN "Reverted" ELSE "RollingBackRuntime"]
    /\ UNCHANGED <<txOrigin, txMode, txActor, txTenant, autoCommit, txSourceGhostID, ghostDraftID, ghostConfirmed, ghostStatus, ghostOwnerActor, ghostBoundTenant, ghostDryRunPassed, ghostExpectedHead, ghostBoundTargets, ghostBoundOpKind, ghostBoundReqIP, ghostRejectObserved, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, liveIP, prevSpec, prevIP, crashUsed>>

TerminalStutter ==
    /\ gitLease = "Free"
    /\ \A t \in TxIDs :
        txPhase[t] \in {"Idle", "Done", "Degraded", "Aborted", "RejectedStaleHead", "RejectedGhostPolicy", "Reverted"}
    /\ UNCHANGED vars

Next ==
    \/ \E t \in TxIDs, p \in CandidatePlans :
        StageUserCart(t, p.targets, p.opMap, p.ipMap)
    \/ \E t \in TxIDs, p \in CandidatePlans :
        CompileJevGhostIntent(t, p.targets, p.opMap, p.ipMap)
    \/ \E t \in TxIDs, p \in CandidatePlans :
        EditDraftCart(t, p.targets, p.opMap, p.ipMap)
    \/ \E t \in TxIDs, r \in Resources, pair \in SingleResChoices :
        StartImmediateSingleOp(t, r, pair[1], pair[2])
    \/ \E t \in TxIDs, v \in GhostViolations :
        AttemptInvalidGhostCommit(t, v)
    \/ \E t \in TxIDs, r \in Resources :
        \/ AcquireNextOpLock(t, r)
        \/ AbortOnLockOrPreFlightConflict(t, r)
        \/ ObserveNicCutoverOrStop(t, r)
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
    /\ ghostRejectObserved \in BOOLEAN
    /\ stagedValidated \in [TxIDs -> BOOLEAN]
    /\ txExpectedHead \in [TxIDs -> (-1)..MaxRevs]
    /\ txCommitRev \in [TxIDs -> 0..MaxRevs]
    /\ rollbackCommitRev \in [TxIDs -> 0..MaxRevs]
    /\ txEdited \in [TxIDs -> BOOLEAN]
    /\ txTargets \in [TxIDs -> SUBSET Resources]
    /\ txOpKind \in [TxIDs -> [Resources -> OpKinds]]
    /\ txReqIP \in [TxIDs -> [Resources -> IPs \cup {"None"}]]
    /\ txLockCursor \in [TxIDs -> SUBSET Resources]
    /\ txClaimedIPs \in [TxIDs -> SUBSET IPs]
    /\ gitLease \in TxIDs \cup {"Free"}
    /\ ipLock \in [IPs -> Resources \cup {"Free"}]
    /\ clusterState \in [Resources -> ClusterStates]
    /\ liveIP \in [Resources -> IPs \cup {"None"}]
    /\ desiredIP \in [Resources -> IPs \cup {"None"}]
    /\ committedSpec \in [Resources -> 0..MaxSpec]
    /\ prevSpec \in [TxIDs -> [Resources -> 0..MaxSpec]]
    /\ prevIP \in [TxIDs -> [Resources -> IPs \cup {"None"}]]
    /\ treeRev \in 0..MaxRevs
    /\ commitCount \in 0..MaxRevs
    /\ snapState \in [0..MaxRevs -> SnapShapes]
    /\ firstSnapState \in [0..MaxRevs -> SnapShapes]
    /\ snapRecorded \in [0..MaxRevs -> BOOLEAN]
    /\ crashUsed \in BOOLEAN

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
            /\ txExpectedHead[t] = ghostExpectedHead
            /\ txExpectedHead[t] >= 0

GhostEditInvalidatesDryRun ==
    \A t \in TxIDs :
        (txOrigin[t] = "JevGhost" /\ txPhase[t] = "Drafting" /\
         (ghostBoundTargets # txTargets[t] \/ ghostBoundOpKind # txOpKind[t] \/ ghostBoundReqIP # txReqIP[t])) =>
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
        clusterState[r] \in {"Running", "Deleting", "Degraded"} =>
            /\ liveIP[r] \in IPs
            /\ ipLock[liveIP[r]] = r
    /\ \A r \in Resources :
        clusterState[r] \in {"Provisioning", "Degraded"} =>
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

GitLeaseExclusiveWriter ==
    \A t \in TxIDs :
        (gitLease = t) <=> (txPhase[t] = "LeaseHeld")

NoLockLeakOnAbort ==
    /\ \A t \in TxIDs :
        txPhase[t] \in {"Idle", "Drafting", "Aborted", "RejectedStaleHead", "RejectedGhostPolicy", "Done", "Reverted"} =>
            /\ txClaimedIPs[t] = {}
            /\ gitLease # t
    /\ \A t \in TxIDs :
        txPhase[t] = "Degraded" => gitLease # t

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
          \/ txPhase[t] \in {"DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Degraded", "Restoring", "RollingBackRuntime"}
          \/ (txPhase[t] = "Reverted" /\
              ~\E other \in TxIDs \ {t} :
                  r \in txTargets[other] /\ txOpKind[other][r] = "Delete" /\ txCommitRev[other] > rollbackCommitRev[t]))) =>
            clusterState[r] # "Deleted"

BatchRollbackAtomicity ==
    \A t \in TxIDs :
        (txPhase[t] \in {"RollingBackRuntime", "Reverted"} \/ rollbackCommitRev[t] > 0) =>
            LET k == rollbackCommitRev[t] IN
            /\ k > 0
            /\ k <= treeRev
            /\ \A r \in txTargets[t] :
                IF txOpKind[t][r] = "Create"
                THEN snapState[k][r] = [present |-> FALSE, ip |-> "None", spec |-> 0]
                ELSE snapState[k][r] = [present |-> TRUE, ip |-> prevIP[t][r], spec |-> prevSpec[t][r]]
            /\ \A other \in Resources \ txTargets[t] :
                snapState[k][other] = snapState[k - 1][other]

ResourceHasUnsettledTx(r) ==
    \E t \in TxIDs :
        /\ r \in txTargets[t]
        /\ (\/ (txPhase[t] = "Locking" /\ r \notin txLockCursor[t])
            \/ txPhase[t] \in {"DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Restoring", "RollingBackRuntime"}
            \/ (txPhase[t] = "Degraded" /\
                (\/ liveIP[r] # desiredIP[r]
                 \/ clusterState[r] # (IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Running"))))

LockReleasedOnTerminalState ==
    /\ \A r \in Resources :
        (clusterState[r] \in {"Absent", "Deleted"} /\ ~ResourceHasUnsettledTx(r)) =>
            /\ liveIP[r] = "None"
            /\ desiredIP[r] = "None"
            /\ \A ip \in IPs : ipLock[ip] # r
    /\ \A r \in Resources :
        (clusterState[r] = "Running" /\ ~ResourceHasUnsettledTx(r)) =>
            /\ liveIP[r] = desiredIP[r]
            /\ liveIP[r] \in IPs
            /\ \A ip \in IPs : (ipLock[ip] = r <=> ip = liveIP[r])

====
