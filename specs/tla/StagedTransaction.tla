---- MODULE StagedTransaction ----
EXTENDS Naturals, FiniteSets

CONSTANTS TxIDs, Resources, IPs, MaxSpec, MaxRevs

VARIABLES
    txOrigin,
    txMode,
    txPhase,
    autoCommit,
    ghostDryRunPassed,
    ghostConfirmed,
    txTargets,
    txOpKind,
    txReqIP,
    txLockCursor,
    txClaimedIPs,
    gitLease,
    ipLock,
    clusterState,
    committedSpec,
    prevSpec,
    treeRev

vars == <<txOrigin, txMode, txPhase, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, committedSpec, prevSpec, treeRev>>

Origins == {"None", "UserImmediate", "UserStaged", "JevGhost"}
Modes == {"NONE", "IMMEDIATE", "STAGED"}
Phases == {"Idle", "Drafting", "Locking", "DryRun", "Committing", "Monitoring", "Done", "Degraded", "Restoring", "Aborted", "Reverted"}
OpKinds == {"None", "Create", "Update"}
ClusterStates == {"Absent", "Provisioning", "Running", "Degraded", "Deleted"}

InFlightOnResource(r, excludeTx) ==
    \E other \in TxIDs \ {excludeTx} :
        /\ r \in txTargets[other]
        /\ txPhase[other] \in {"DryRun", "Committing", "Monitoring", "Restoring"}
        /\ (txPhase[other] = "Locking" => r \notin txLockCursor[other])

ResourceLockedByOtherTx(r, excludeTx) ==
    \E other \in TxIDs \ {excludeTx} :
        /\ r \in txTargets[other]
        /\ (\/ (txPhase[other] = "Locking" /\ r \notin txLockCursor[other])
            \/ txPhase[other] \in {"DryRun", "Committing", "Monitoring", "Restoring"})

Init ==
    /\ txOrigin = [t \in TxIDs |-> "None"]
    /\ txMode = [t \in TxIDs |-> "NONE"]
    /\ txPhase = [t \in TxIDs |-> "Idle"]
    /\ autoCommit = [t \in TxIDs |-> FALSE]
    /\ ghostDryRunPassed = [t \in TxIDs |-> FALSE]
    /\ ghostConfirmed = [t \in TxIDs |-> FALSE]
    /\ txTargets = [t \in TxIDs |-> {}]
    /\ txOpKind = [t \in TxIDs |-> [r \in Resources |-> "None"]]
    /\ txReqIP = [t \in TxIDs |-> [r \in Resources |-> "None"]]
    /\ txLockCursor = [t \in TxIDs |-> {}]
    /\ txClaimedIPs = [t \in TxIDs |-> {}]
    /\ gitLease = "Free"
    /\ ipLock = [ip \in IPs |-> "Free"]
    /\ clusterState = [r \in Resources |-> "Absent"]
    /\ committedSpec = [r \in Resources |-> 0]
    /\ prevSpec = [t \in TxIDs |-> [r \in Resources |-> 0]]
    /\ treeRev = 0

ValidOpPlan(targets, opMap, ipMap) ==
    /\ targets # {}
    /\ \A r \in Resources :
        IF r \in targets
        THEN /\ opMap[r] \in {"Create", "Update"}
             /\ (opMap[r] = "Create" =>
                    /\ clusterState[r] \in {"Absent", "Deleted"}
                    /\ committedSpec[r] = 0
                    /\ ipMap[r] \in IPs)
             /\ (opMap[r] = "Update" =>
                    /\ clusterState[r] = "Running"
                    /\ committedSpec[r] < MaxSpec
                    /\ ipMap[r] = "None")
        ELSE /\ opMap[r] = "None"
             /\ ipMap[r] = "None"
    /\ \A r1, r2 \in targets :
        (r1 # r2 /\ ipMap[r1] # "None" /\ ipMap[r2] # "None") => ipMap[r1] # ipMap[r2]

StageUserCart(t, targets, opMap, ipMap) ==
    /\ txPhase[t] = "Idle"
    /\ treeRev < MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap)
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "UserStaged"]
    /\ txMode' = [txMode EXCEPT ![t] = "STAGED"]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Drafting"]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ ghostDryRunPassed' = [ghostDryRunPassed EXCEPT ![t] = FALSE]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<gitLease, ipLock, clusterState, committedSpec, prevSpec, treeRev>>

StartImmediateSingleOp(t, r, opKind, ip) ==
    LET targets == {r}
        opMap == [x \in Resources |-> IF x = r THEN opKind ELSE "None"]
        ipMap == [x \in Resources |-> IF x = r THEN ip ELSE "None"]
    IN
    /\ txPhase[t] = "Idle"
    /\ treeRev < MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap)
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "UserImmediate"]
    /\ txMode' = [txMode EXCEPT ![t] = "IMMEDIATE"]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ ghostDryRunPassed' = [ghostDryRunPassed EXCEPT ![t] = FALSE]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = targets]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<gitLease, ipLock, clusterState, committedSpec, prevSpec, treeRev>>

CompileJevGhostIntent(t, targets, opMap, ipMap) ==
    /\ txPhase[t] = "Idle"
    /\ treeRev < MaxRevs
    /\ ValidOpPlan(targets, opMap, ipMap)
    /\ txOrigin' = [txOrigin EXCEPT ![t] = "JevGhost"]
    /\ txMode' = [txMode EXCEPT ![t] = "STAGED"]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Drafting"]
    /\ autoCommit' = [autoCommit EXCEPT ![t] = FALSE]
    /\ ghostDryRunPassed' = [ghostDryRunPassed EXCEPT ![t] = FALSE]
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = FALSE]
    /\ txTargets' = [txTargets EXCEPT ![t] = targets]
    /\ txOpKind' = [txOpKind EXCEPT ![t] = opMap]
    /\ txReqIP' = [txReqIP EXCEPT ![t] = ipMap]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ UNCHANGED <<gitLease, ipLock, clusterState, committedSpec, prevSpec, treeRev>>

ValidateGhostBlueprint(t) ==
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "JevGhost"
    /\ ghostDryRunPassed[t] = FALSE
    /\ ValidOpPlan(txTargets[t], txOpKind[t], txReqIP[t])
    /\ \A r \in txTargets[t] :
        txOpKind[t][r] = "Create" => ipLock[txReqIP[t][r]] = "Free"
    /\ ghostDryRunPassed' = [ghostDryRunPassed EXCEPT ![t] = TRUE]
    /\ UNCHANGED <<txOrigin, txMode, txPhase, autoCommit, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, committedSpec, prevSpec, treeRev>>

ConfirmGhostAndBeginCommit(t) ==
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "JevGhost"
    /\ txMode[t] = "STAGED"
    /\ autoCommit[t] = FALSE
    /\ ghostDryRunPassed[t] = TRUE
    /\ ghostConfirmed' = [ghostConfirmed EXCEPT ![t] = TRUE]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = txTargets[t]]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, txTargets, txOpKind, txReqIP, txClaimedIPs, gitLease, ipLock, clusterState, committedSpec, prevSpec, treeRev>>

SubmitUserStagedCart(t) ==
    /\ txPhase[t] = "Drafting"
    /\ txOrigin[t] = "UserStaged"
    /\ txMode[t] = "STAGED"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Locking"]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = txTargets[t]]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txClaimedIPs, gitLease, ipLock, clusterState, committedSpec, prevSpec, treeRev>>

DiscardDraft(t) ==
    /\ txPhase[t] = "Drafting"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, committedSpec, prevSpec, treeRev>>

CanAcquireResourceOp(t, r) ==
    /\ ~ResourceLockedByOtherTx(r, t)
    /\ IF txOpKind[t][r] = "Create"
       THEN /\ clusterState[r] \in {"Absent", "Deleted"}
            /\ committedSpec[r] = 0
            /\ ipLock[txReqIP[t][r]] = "Free"
       ELSE /\ clusterState[r] = "Running"
            /\ committedSpec[r] < MaxSpec

AcquireNextOpLock(t, r) ==
    /\ txPhase[t] = "Locking"
    /\ r \in txLockCursor[t]
    /\ CanAcquireResourceOp(t, r)
    /\ IF txOpKind[t][r] = "Create"
       THEN LET ip == txReqIP[t][r] IN
            /\ ipLock' = [ipLock EXCEPT ![ip] = r]
            /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = @ \cup {ip}]
       ELSE UNCHANGED <<ipLock, txClaimedIPs>>
    /\ LET remaining == txLockCursor[t] \ {r} IN
       /\ txLockCursor' = [txLockCursor EXCEPT ![t] = remaining]
       /\ txPhase' = [txPhase EXCEPT ![t] = IF remaining = {} THEN "DryRun" ELSE "Locking"]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, gitLease, clusterState, committedSpec, prevSpec, treeRev>>

AbortOnLockOrPreFlightConflict(t, r) ==
    /\ txPhase[t] = "Locking"
    /\ r \in txLockCursor[t]
    /\ ~CanAcquireResourceOp(t, r)
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ txLockCursor' = [txLockCursor EXCEPT ![t] = {}]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, gitLease, clusterState, committedSpec, prevSpec, treeRev>>

FailStage2DryRun(t) ==
    /\ txPhase[t] = "DryRun"
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, clusterState, committedSpec, prevSpec, treeRev>>

AbortIfRevBudgetExhausted(t) ==
    /\ txPhase[t] = "DryRun"
    /\ treeRev = MaxRevs
    /\ ipLock' = [ip \in IPs |-> IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ txPhase' = [txPhase EXCEPT ![t] = "Aborted"]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, clusterState, committedSpec, prevSpec, treeRev>>

PassDryRunAcquireGitLease(t) ==
    /\ txPhase[t] = "DryRun"
    /\ gitLease = "Free"
    /\ treeRev < MaxRevs
    /\ gitLease' = t
    /\ txPhase' = [txPhase EXCEPT ![t] = "Committing"]
    /\ prevSpec' = [prevSpec EXCEPT ![t] = [r \in Resources |-> committedSpec[r]]]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, ipLock, clusterState, committedSpec, treeRev>>

CommitBatchAndReleaseGitLease(t) ==
    /\ txPhase[t] = "Committing"
    /\ gitLease = t
    /\ treeRev < MaxRevs
    /\ gitLease' = "Free"
    /\ treeRev' = treeRev + 1
    /\ txPhase' = [txPhase EXCEPT ![t] = "Monitoring"]
    /\ committedSpec' = [r \in Resources |->
        IF r \in txTargets[t] THEN committedSpec[r] + 1 ELSE committedSpec[r]]
    /\ clusterState' = [r \in Resources |->
        IF r \in txTargets[t] /\ txOpKind[t][r] = "Create"
        THEN "Provisioning"
        ELSE clusterState[r]]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, ipLock, prevSpec>>

BatchReconcileSucceeds(t) ==
    /\ txPhase[t] = "Monitoring"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Done"]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ clusterState' = [r \in Resources |->
        IF r \in txTargets[t] THEN "Running" ELSE clusterState[r]]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, ipLock, committedSpec, prevSpec, treeRev>>

BatchTransientDegraded(t) ==
    /\ txPhase[t] = "Monitoring"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Degraded"]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ clusterState' = [r \in Resources |->
        IF r \in txTargets[t] THEN "Degraded" ELSE clusterState[r]]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, ipLock, committedSpec, prevSpec, treeRev>>

BatchFatalFailureTriggersRevert(t) ==
    /\ txPhase[t] = "Monitoring"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Restoring"]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, txClaimedIPs, gitLease, ipLock, clusterState, committedSpec, prevSpec, treeRev>>

CompleteBatchRollback(t) ==
    /\ txPhase[t] = "Restoring"
    /\ gitLease = "Free"
    /\ txPhase' = [txPhase EXCEPT ![t] = "Reverted"]
    /\ treeRev' = IF treeRev < MaxRevs THEN treeRev + 1 ELSE treeRev
    /\ ipLock' = [ip \in IPs |->
        IF ip \in txClaimedIPs[t] THEN "Free" ELSE ipLock[ip]]
    /\ txClaimedIPs' = [txClaimedIPs EXCEPT ![t] = {}]
    /\ clusterState' = [r \in Resources |->
        IF r \in txTargets[t]
        THEN IF txOpKind[t][r] = "Create" THEN "Deleted" ELSE "Running"
        ELSE clusterState[r]]
    /\ committedSpec' = [r \in Resources |->
        IF r \in txTargets[t]
        THEN IF txOpKind[t][r] = "Create" THEN 0 ELSE prevSpec[t][r]
        ELSE committedSpec[r]]
    /\ UNCHANGED <<txOrigin, txMode, autoCommit, ghostDryRunPassed, ghostConfirmed, txTargets, txOpKind, txReqIP, txLockCursor, gitLease, prevSpec>>

TerminalStutter ==
    /\ gitLease = "Free"
    /\ \A t \in TxIDs :
        txPhase[t] \in {"Idle", "Done", "Degraded", "Aborted", "Reverted"}
    /\ UNCHANGED vars

Next ==
    \/ \E t \in TxIDs, targets \in SUBSET Resources,
          opMap \in [Resources -> OpKinds], ipMap \in [Resources -> IPs \cup {"None"}] :
        \/ StageUserCart(t, targets, opMap, ipMap)
        \/ CompileJevGhostIntent(t, targets, opMap, ipMap)
    \/ \E t \in TxIDs, r \in Resources, opKind \in {"Create", "Update"}, ip \in IPs \cup {"None"} :
        StartImmediateSingleOp(t, r, opKind, ip)
    \/ \E t \in TxIDs, r \in Resources :
        \/ AcquireNextOpLock(t, r)
        \/ AbortOnLockOrPreFlightConflict(t, r)
    \/ \E t \in TxIDs :
        \/ ValidateGhostBlueprint(t)
        \/ ConfirmGhostAndBeginCommit(t)
        \/ SubmitUserStagedCart(t)
        \/ DiscardDraft(t)
        \/ FailStage2DryRun(t)
        \/ AbortIfRevBudgetExhausted(t)
        \/ PassDryRunAcquireGitLease(t)
        \/ CommitBatchAndReleaseGitLease(t)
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
    /\ autoCommit \in [TxIDs -> BOOLEAN]
    /\ ghostDryRunPassed \in [TxIDs -> BOOLEAN]
    /\ ghostConfirmed \in [TxIDs -> BOOLEAN]
    /\ txTargets \in [TxIDs -> SUBSET Resources]
    /\ txOpKind \in [TxIDs -> [Resources -> OpKinds]]
    /\ txReqIP \in [TxIDs -> [Resources -> IPs \cup {"None"}]]
    /\ txLockCursor \in [TxIDs -> SUBSET Resources]
    /\ txClaimedIPs \in [TxIDs -> SUBSET IPs]
    /\ gitLease \in TxIDs \cup {"Free"}
    /\ ipLock \in [IPs -> Resources \cup {"Free"}]
    /\ clusterState \in [Resources -> ClusterStates]
    /\ committedSpec \in [Resources -> 0..MaxSpec]
    /\ prevSpec \in [TxIDs -> [Resources -> 0..MaxSpec]]
    /\ treeRev \in 0..MaxRevs

GhostNeverAutoCommits ==
    \A t \in TxIDs :
        txOrigin[t] = "JevGhost" =>
            /\ autoCommit[t] = FALSE
            /\ txMode[t] = "STAGED"
            /\ (txPhase[t] = "Drafting" => txClaimedIPs[t] = {} /\ gitLease # t)

GhostRequiresDryRunAndConfirm ==
    \A t \in TxIDs :
        (txOrigin[t] = "JevGhost" /\
         txPhase[t] \in {"Locking", "DryRun", "Committing", "Monitoring", "Done", "Degraded", "Restoring", "Reverted"}) =>
            /\ ghostDryRunPassed[t] = TRUE
            /\ ghostConfirmed[t] = TRUE

NoDoubleIPAllocation ==
    /\ \A ip \in IPs :
        ipLock[ip] = "Free" \/ (\E r \in Resources : ipLock[ip] = r)
    /\ \A r \in Resources, ip1 \in IPs, ip2 \in IPs :
        (ipLock[ip1] = r /\ ipLock[ip2] = r) => ip1 = ip2

GitLeaseExclusiveWriter ==
    \A t \in TxIDs :
        (gitLease = t) <=> (txPhase[t] = "Committing")

NoLockLeakOnAbort ==
    \A t \in TxIDs :
        txPhase[t] \in {"Idle", "Drafting", "Aborted", "Done", "Degraded", "Reverted"} =>
            txClaimedIPs[t] = {}

RunningVMRetainsIPLock ==
    \A r \in Resources :
        clusterState[r] = "Running" => \E ip \in IPs : ipLock[ip] = r

UpdateNeverDeletesRunningVM ==
    \A t \in TxIDs, r \in Resources :
        (r \in txTargets[t] /\ txOpKind[t][r] = "Update" /\
         txPhase[t] \in {"Locking", "DryRun", "Committing", "Monitoring", "Restoring", "Reverted"}) =>
            clusterState[r] # "Deleted"

BatchRollbackAtomicity ==
    \A t \in TxIDs :
        txPhase[t] = "Reverted" =>
            \A r \in txTargets[t] :
                /\ (txOpKind[t][r] = "Create" /\ ~ResourceLockedByOtherTx(r, t) =>
                        clusterState[r] # "Provisioning")
                /\ (txOpKind[t][r] = "Update" /\ ~ResourceLockedByOtherTx(r, t) =>
                        clusterState[r] \in {"Running", "Degraded"})

LockReleasedOnTerminalState ==
    \A r \in Resources :
        (clusterState[r] \in {"Absent", "Deleted"} /\
         ~(\E t \in TxIDs :
             /\ r \in txTargets[t]
             /\ (\/ (txPhase[t] = "Locking" /\ r \notin txLockCursor[t])
                 \/ txPhase[t] \in {"DryRun", "Committing", "Monitoring", "Restoring"}))) =>
            \A ip \in IPs : ipLock[ip] # r

====
