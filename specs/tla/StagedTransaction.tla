---- MODULE StagedTransaction ----
EXTENDS Integers, FiniteSets

CONSTANTS TxIDs, Resources, IPs, MaxSpec, MaxRevs

VARIABLES
    txOrigin,
    txMode,
    txPhase,
    txTenant,
    autoCommit,
    ghostDraftID,
    ghostBoundTenant,
    ghostDryRunPassed,
    ghostConfirmed,
    ghostBoundOpKind,
    ghostBoundReqIP,
    stagedValidated,
    txExpectedHead,
    txCommitRev,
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
    committedSpec,
    prevSpec,
    prevIP,
    treeRev,
    commitCount,
    snapState,
    firstSnapState,
    snapRecorded,
    crashUsed

vars == <<txOrigin, txMode, txPhase, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

Origins == {"None", "UserImmediate", "UserStaged", "JevGhost"}
Modes == {"NONE", "IMMEDIATE", "STAGED"}
Phases == {
    "Idle", "Drafting", "Locking", "DryRun", "LeaseHeld",
    "CommittedUnwatched", "CrashedUnwatched", "Monitoring",
    "Done", "Degraded", "Restoring",
    "Aborted", "RejectedStaleHead", "Reverted"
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
            \/ txPhase[other] \in {"DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Restoring"})

ActiveRollbackReserves(excludeTx) ==
    Cardinality({other \in TxIDs \ {excludeTx} : txPhase[other] \in CommittedInFlightPhases})

Init ==
    /\ txOrigin = [t \in TxIDs |-> "None"]
    /\ txMode = [t \in TxIDs |-> "NONE"]
    /\ txPhase = [t \in TxIDs |-> "Idle"]
    /\ txTenant = [t \in TxIDs |-> "None"]
    /\ autoCommit = [t \in TxIDs |-> FALSE]
    /\ ghostDraftID = [t \in TxIDs |-> "None"]
    /\ ghostBoundTenant = [t \in TxIDs |-> "None"]
    /\ ghostDryRunPassed = [t \in TxIDs |-> FALSE]
    /\ ghostConfirmed = [t \in TxIDs |-> FALSE]
    /\ ghostBoundOpKind = [t \in TxIDs |-> [r \in Resources |-> "None"]]
    /\ ghostBoundReqIP = [t \in TxIDs |-> [r \in Resources |-> "None"]]
    /\ stagedValidated = [t \in TxIDs |-> FALSE]
    /\ txExpectedHead = [t \in TxIDs |-> -1]
    /\ txCommitRev = [t \in TxIDs |-> 0]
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
        (r1 # r2 /\ ipMap[r1] # "None" /\ liveIP[r2] # "None") => ipMap[r1] # liveIP[r2]

ValidOpPlan(targets, opMap, ipMap) ==
    /\ targets # {}
    /\ \A r \in Resources :
        IF r \in targets
        THEN /\ opMap[r] \in {"Create", "Update", "Delete"}
             /\ (opMap[r] = "Create" =>
                    /\ clusterState[r] \in {"Absent", "Deleted"}
                    /\ committedSpec[r] = 0
                    /\ ipMap[r] \in IPs)
             /\ (opMap[r] = "Update" =>
                    /\ clusterState[r] = "Running"
                    /\ committedSpec[r] < MaxSpec
                    /\ ipMap[r] \in IPs)
             /\ (opMap[r] = "Delete" =>
                    /\ clusterState[r] = "Running"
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
    /\ txPhase' = [txPhase EXCEPT ![t] = "Drafting"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "prod-core"]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "None"]
    /\ ghostBoundTenant' = [ghostBoundTenant EXCEPT ![t] = "None"]
    /\ ghostDryRunPassed' = [ghostDryRunPassed EXCEPT ![t] = FALSE]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ txCommitRev' = [txCommitRev EXCEPT ![t] = 0]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostBoundOpKind, ghostBoundReqIP, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

StartImmediateSingleOp(t, r, opKind, ip) ==
    LET targets == {r}
        opMap == [x \in Resources |-> IF x = r THEN opKind ELSE "None"]
        ipMap == [x \in Resources |-> IF x = r THEN ip ELSE "None"]
    IN
    /\ NoCrashPending
    /\ txPhase[t] = "Idle"
    /\ treeRev + 2 <= MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap)
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "UserImmediate"]
    /\ txMode' = [txMode EXCEPT ![t] = "IMMEDIATE"]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "prod-core"]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = "None"]
    /\ ghostBoundTenant' = [ghostBoundTenant EXCEPT ![t] = "None"]
    /\ ghostDryRunPassed' = [ghostDryRunPassed EXCEPT ![t] = FALSE]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ txCommitRev' = [txCommitRev EXCEPT ![t] = 0]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = targets]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<ghostBoundOpKind, ghostBoundReqIP, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

CompileJevGhostIntent(t, targets, opMap, ipMap) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Idle"
    /\ treeRev + 2 <= MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap)
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "JevGhost"]
    /\ txMode' = [txMode EXCEPT ![t] = "STAGED"]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Drafting"]
    /\ txTenant' = [txTenant EXCEPT ![t] = "prod-core"]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ ghostDraftID' = [ghostDraftID EXCEPT ![t] = t]
    /\ ghostBoundTenant' = [ghostBoundTenant EXCEPT ![t] = "prod-core"]
    /\ ghostDryRunPassed' = [ghostDryRunPassed EXCEPT ![t] = FALSE]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ ghostBoundOpKind' = [ghostBoundOpKind EXCEPT ![t] = [r \in Resources |-> "None"]]
    /\ ghostBoundReqIP' = [ghostBoundReqIP EXCEPT ![t] = [r \in Resources |-> "None"]]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ txCommitRev' = [txCommitRev EXCEPT ![t] = 0]
    /\ txEdited' = [txEdited EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
    /\ ghostDraftID[t] = t
    /\ ghostBoundTenant[t] = txTenant[t]
    /\ ghostDryRunPassed[t] = FALSE
    /\ DryRunCheckPassesNow(t)
    /\ ghostDryRunPassed' = [ghostDryRunPassed EXCEPT ![t] = TRUE]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ ghostBoundOpKind' = [ghostBoundOpKind EXCEPT ![t] = txOpKind[t]]
    /\ ghostBoundReqIP' = [ghostBoundReqIP EXCEPT ![t] = txReqIP[t]]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ UNCHANGED <<txOrigin, txMode, txPhase, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, stagedValidated, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

ValidateUserStagedCart(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "UserStaged"
    /\ stagedValidated[t] = FALSE
    /\ DryRunCheckPassesNow(t)
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = TRUE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ UNCHANGED <<txOrigin, txMode, txPhase, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

EditDraftCart(t, targets, opMap, ipMap) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txEdited[t] = FALSE
    /\ (ghostDryRunPassed[t] = TRUE \/ stagedValidated[t] = TRUE)
    /\ (targets # txTargets[t] \/ opMap # txOpKind[t] \/ ipMap # txReqIP[t])
    /\ ValidOpPlan(targets, opMap, ipMap)
    /\ txEdited' = [txEdited EXCEPT ![t] = TRUE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ ghostDryRunPassed' = [ghostDryRunPassed EXCEPT ![t] = FALSE]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ stagedValidated' = [stagedValidated EXCEPT ![t] = FALSE]
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = -1]
    /\ UNCHANGED <<txOrigin, txMode, txPhase, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostBoundOpKind, ghostBoundReqIP, txCommitRev, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

ConfirmGhostAndBeginCommit(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "JevGhost"
    /\ txMode[t] = "STAGED"
    /\ autoCommit[t] = FALSE
    /\ ghostDraftID[t] = t
    /\ ghostBoundTenant[t] = txTenant[t]
    /\ ghostDryRunPassed[t] = TRUE
    /\ ghostBoundOpKind[t] = txOpKind[t]
    /\ ghostBoundReqIP[t] = txReqIP[t]
    /\ txExpectedHead[t] >= 0
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = TRUE]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = txTargets[t]]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

SubmitValidatedStagedCart(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "UserStaged"
    /\ txMode[t] = "STAGED"
    /\ stagedValidated[t] = TRUE
    /\ txExpectedHead[t] >= 0
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = txTargets[t]]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

SubmitLegacyStagedCart(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "UserStaged"
    /\ txMode[t] = "STAGED"
    /\ stagedValidated[t] = FALSE
    /\ txExpectedHead[t] = -1
    /\ txExpectedHead' = [txExpectedHead EXCEPT ![t] = treeRev]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = txTargets[t]]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

DiscardDraft(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Drafting"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

CanAcquireResourceOp(t, r) ==
    /\ ~ResourceLockedByOtherTx(r, t)
    /\ NoIntraBatchIPReuse(txTargets[t], txOpKind[t], txReqIP[t])
    /\ CASE txOpKind[t][r] = "Create" ->
                /\ clusterState[r] \in {"Absent", "Deleted"}
                /\ committedSpec[r] = 0
                /\ liveIP[r] = "None"
                /\ ipLock[txReqIP[t][r]] = "Free"
         [] txOpKind[t][r] = "Update" ->
                /\ clusterState[r] = "Running"
                /\ committedSpec[r] < MaxSpec
                /\ liveIP[r] \in IPs
                /\ ipLock[liveIP[r]] = r
                /\ (txReqIP[t][r] = liveIP[r] \/ ipLock[txReqIP[t][r]] = "Free")
         [] txOpKind[t][r] = "Delete" ->
                /\ clusterState[r] = "Running"
                /\ liveIP[r] \in IPs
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
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, gitLease, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

AbortOnLockOrPreFlightConflict(t, r) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Locking"
    /\ r \in txLockCursor[t]
    /\ ~CanAcquireResourceOp(t, r)
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, gitLease, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

FailStage2DryRun(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "DryRun"
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

AcquireGitLease(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "DryRun"
    /\ gitLease = "Free"
    /\ gitLease' = t
    /\ txPhase' = [txPhase EXCEPT ![t] = "LeaseHeld"]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

RejectStaleHeadUnderLease(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "LeaseHeld"
    /\ gitLease = t
    /\ treeRev # txExpectedHead[t]
    /\ gitLease' = "Free"
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ txPhase' = [txPhase EXCEPT ![t] = "RejectedStaleHead"]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

AbortGitCommitFailure(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "LeaseHeld"
    /\ gitLease = t
    /\ gitLease' = "Free"
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

CommitBatchUnderLease(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "LeaseHeld"
    /\ gitLease = t
    /\ txExpectedHead[t] >= 0
    /\ treeRev = txExpectedHead[t]
    /\ treeRev + 2 + ActiveRollbackReserves(t) <= MaxRevs
    /\ LET nextRev == treeRev + 1
           nextSpec == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Delete" THEN 0 ELSE committedSpec[r] + 1
                ELSE committedSpec[r]]
           nextLiveIP == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Delete" THEN liveIP[r] ELSE txReqIP[t][r]
                ELSE liveIP[r]]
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
       /\ prevSpec' = [prevSpec EXCEPT ![t] = committedSpec]
       /\ prevIP' = [prevIP EXCEPT ![t] = liveIP]
       /\ committedSpec' = nextSpec
       /\ liveIP' = nextLiveIP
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
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, ipLock, crashUsed>>

RegisterBatchWatchdog(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "CommittedUnwatched"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Monitoring"]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
       /\ txPhase' = [x \in TxIDs |->
            IF x = t THEN "CrashedUnwatched"
            ELSE IF txPhase[x] \in {"Drafting", "Locking", "DryRun"} THEN "Aborted"
            ELSE txPhase[x]]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, gitLease, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded>>

PostCommitCrashRecover(t) ==
    /\ txPhase[t] = "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Monitoring"]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

BatchReconcileSucceeds(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Monitoring"
    /\ LET retiredIPs == {ip \in IPs :
            \E r \in txTargets[t] :
                \/ (txOpKind[t][r] = "Delete" /\ prevIP[t][r] = ip /\ ipLock[ip] = r)
                \/ (txOpKind[t][r] = "Update" /\ prevIP[t][r] = ip /\ prevIP[t][r] # txReqIP[t][r] /\ ipLock[ip] = r)}
       IN
       /\ txPhase' = [txPhase EXCEPT ![t] = "Done"]
       /\ ipLock' = [ip \in IPs |-> IF ip \in retiredIPs THEN "Free" ELSE ipLock[ip]]
       /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
       /\ liveIP' = [r \in Resources |->
            IF r \in txTargets[t] /\ txOpKind[t][r] = "Delete" THEN "None" ELSE liveIP[r]]
       /\ clusterState' = [r \in Resources |->
            IF r \in txTargets[t]
            THEN IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Running"
            ELSE clusterState[r]]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

BatchTransientDegraded(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Monitoring"
    /\ LET retiredIPs == {ip \in IPs :
            \E r \in txTargets[t] :
                \/ (txOpKind[t][r] = "Delete" /\ prevIP[t][r] = ip /\ ipLock[ip] = r)
                \/ (txOpKind[t][r] = "Update" /\ prevIP[t][r] = ip /\ prevIP[t][r] # txReqIP[t][r] /\ ipLock[ip] = r)}
       IN
       /\ txPhase' = [txPhase EXCEPT ![t] = "Degraded"]
       /\ ipLock' = [ip \in IPs |-> IF ip \in retiredIPs THEN "Free" ELSE ipLock[ip]]
       /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
       /\ liveIP' = [r \in Resources |->
            IF r \in txTargets[t] /\ txOpKind[t][r] = "Delete" THEN "None" ELSE liveIP[r]]
       /\ clusterState' = [r \in Resources |->
            IF r \in txTargets[t]
            THEN IF txOpKind[t][r] = "Delete" THEN "Deleted" ELSE "Degraded"
            ELSE clusterState[r]]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

BatchFatalFailureTriggersRevert(t) ==
    /\ NoCrashPending
    /\ txPhase[t] = "Monitoring"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Restoring"]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, liveIP, committedSpec, prevSpec, prevIP, treeRev, commitCount, snapState, firstSnapState, snapRecorded, crashUsed>>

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
           restoredIP == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Create" THEN "None" ELSE prevIP[t][r]
                ELSE liveIP[r]]
           nextSnap == [r \in Resources |->
                IF r \in txTargets[t]
                THEN IF txOpKind[t][r] = "Create"
                     THEN [present |-> FALSE, ip |-> "None", spec |-> 0]
                     ELSE [present |-> TRUE, ip |-> prevIP[t][r], spec |-> prevSpec[t][r]]
                ELSE snapState[treeRev][r]]
       IN
       /\ txPhase' = [txPhase EXCEPT ![t] = "Reverted"]
       /\ treeRev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ ipLock' = [ip \in IPs |->
            IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
       /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
       /\ liveIP' = restoredIP
       /\ committedSpec' = restoredSpec
       /\ clusterState' = [r \in Resources |->
            IF r \in txTargets[t]
            THEN IF txOpKind[t][r] = "Create" THEN "Deleted" ELSE "Running"
            ELSE clusterState[r]]
       /\ snapState' = [snapState EXCEPT ![nextRev] = nextSnap]
       /\ firstSnapState' = [firstSnapState EXCEPT ![nextRev] =
            IF ~snapRecorded[nextRev] THEN nextSnap ELSE firstSnapState[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
    /\ UNCHANGED <<txOrigin, txMode, txTenant, autoCommit, ghostDraftID, ghostBoundTenant, ghostDryRunPassed, ghostConfirmed, ghostBoundOpKind, ghostBoundReqIP, stagedValidated, txExpectedHead, txCommitRev, txEdited, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, prevSpec, prevIP, crashUsed>>

TerminalStutter ==
    /\ gitLease = "Free"
    /\ \A t \in TxIDs :
        txPhase[t] \in {"Idle", "Done", "Degraded", "Aborted", "RejectedStaleHead", "Reverted"}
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
    \/ \E t \in TxIDs, r \in Resources :
        \/ AcquireNextOpLock(t, r)
        \/ AbortOnLockOrPreFlightConflict(t, r)
    \/ \E t \in TxIDs :
        \/ ValidateGhostBlueprint(t)
        \/ ValidateUserStagedCart(t)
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
        \/ BatchReconcileSucceeds(t)
        \/ BatchTransientDegraded(t)
        \/ BatchFatalFailureTriggersRevert(t)
        \/ CompleteBatchRollback(t)
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ txOrigin \in [TxIDs -> Origins]
    /\ txMode \in [TxIDs -> Modes]
    /\ txPhase \in [TxIDs -> Phases]
    /\ txTenant \in [TxIDs -> {"None", "prod-core"}]
    /\ autoCommit \in [TxIDs -> BOOLEAN]
    /\ ghostDraftID \in [TxIDs -> TxIDs \cup {"None"}]
    /\ ghostBoundTenant \in [TxIDs -> {"None", "prod-core"}]
    /\ ghostDryRunPassed \in [TxIDs -> BOOLEAN]
    /\ ghostConfirmed \in [TxIDs -> BOOLEAN]
    /\ ghostBoundOpKind \in [TxIDs -> [Resources -> OpKinds]]
    /\ ghostBoundReqIP \in [TxIDs -> [Resources -> IPs \cup {"None"}]]
    /\ stagedValidated \in [TxIDs -> BOOLEAN]
    /\ txExpectedHead \in [TxIDs -> (-1)..MaxRevs]
    /\ txCommitRev \in [TxIDs -> 0..MaxRevs]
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
        txOrigin[t] = "JevGhost" =>
            /\ autoCommit[t] = FALSE
            /\ txMode[t] = "STAGED"
            /\ ghostDraftID[t] = t
            /\ ghostBoundTenant[t] = txTenant[t]
            /\ (txPhase[t] = "Drafting" => txClaimedIPs[t] = {} /\ gitLease # t)

GhostRequiresDryRunAndConfirm ==
    \A t \in TxIDs :
        (txOrigin[t] = "JevGhost" /\
         txPhase[t] \notin {"Idle", "Drafting", "Aborted"}) =>
            /\ ghostDraftID[t] = t
            /\ ghostBoundTenant[t] = txTenant[t]
            /\ ghostDryRunPassed[t] = TRUE
            /\ ghostConfirmed[t] = TRUE
            /\ ghostBoundOpKind[t] = txOpKind[t]
            /\ ghostBoundReqIP[t] = txReqIP[t]
            /\ txExpectedHead[t] >= 0

GhostEditInvalidatesDryRun ==
    \A t \in TxIDs :
        (txOrigin[t] = "JevGhost" /\ txPhase[t] = "Drafting" /\
         (ghostBoundOpKind[t] # txOpKind[t] \/ ghostBoundReqIP[t] # txReqIP[t])) =>
            /\ ghostDryRunPassed[t] = FALSE
            /\ ghostConfirmed[t] = FALSE
            /\ txExpectedHead[t] = -1

NoDuplicateLiveIP ==
    /\ \A ip \in IPs :
        ipLock[ip] = "Free" \/ (\E r \in Resources : ipLock[ip] = r)
    /\ \A r1, r2 \in Resources :
        (r1 # r2 /\ liveIP[r1] # "None" /\
         clusterState[r1] \in {"Provisioning", "Running", "Deleting", "Degraded"} /\
         clusterState[r2] \in {"Provisioning", "Running", "Deleting", "Degraded"}) =>
            liveIP[r1] # liveIP[r2]
    /\ \A r \in Resources :
        clusterState[r] \in {"Provisioning", "Running", "Deleting", "Degraded"} =>
            /\ liveIP[r] \in IPs
            /\ ipLock[liveIP[r]] = r

GitLeaseExclusiveWriter ==
    \A t \in TxIDs :
        (gitLease = t) <=> (txPhase[t] = "LeaseHeld")

NoLockLeakOnAbort ==
    \A t \in TxIDs :
        txPhase[t] \in {"Idle", "Drafting", "Aborted", "RejectedStaleHead", "Done", "Degraded", "Reverted"} =>
            /\ txClaimedIPs[t] = {}
            /\ gitLease # t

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
         txPhase[t] \in {"Locking", "DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Restoring", "Reverted"}) =>
            clusterState[r] # "Deleted"

BatchRollbackAtomicity ==
    \A t \in TxIDs :
        txPhase[t] = "Reverted" =>
            \A r \in txTargets[t] :
                /\ (txOpKind[t][r] = "Create" /\ ~ResourceLockedByOtherTx(r, t) =>
                        clusterState[r] # "Provisioning")
                /\ (txOpKind[t][r] \in {"Update", "Delete"} /\ ~ResourceLockedByOtherTx(r, t) =>
                        clusterState[r] \in {"Running", "Degraded", "Deleted"})

LockReleasedOnTerminalState ==
    /\ \A r \in Resources :
        (clusterState[r] \in {"Absent", "Deleted"} /\
         ~(\E t \in TxIDs :
             /\ r \in txTargets[t]
             /\ (\/ (txPhase[t] = "Locking" /\ r \notin txLockCursor[t])
                 \/ txPhase[t] \in {"DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Restoring"}))) =>
            /\ liveIP[r] = "None"
            /\ \A ip \in IPs : ipLock[ip] # r
    /\ \A r \in Resources :
        (clusterState[r] \in {"Running", "Degraded"} /\
         ~(\E t \in TxIDs :
             /\ r \in txTargets[t]
             /\ (\/ (txPhase[t] = "Locking" /\ r \notin txLockCursor[t])
                 \/ txPhase[t] \in {"DryRun", "LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Monitoring", "Restoring"}))) =>
            \A ip \in IPs : (ipLock[ip] = r => ip = liveIP[r])

====
