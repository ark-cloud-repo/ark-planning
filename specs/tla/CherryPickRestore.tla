---- MODULE CherryPickRestore ----
EXTENDS Naturals, FiniteSets

CONSTANTS Resources, IPs, Specs, MaxRevs

VARIABLES
    rev,
    snapPresent,
    snapIP,
    snapSpec,
    liveState,
    liveIP,
    liveSpec,
    ipLock,
    gitLease,
    cpPhase,
    cpSnapRev,
    cpBaseHead,
    cpTarget,
    cpDesiredIP,
    cpDesiredSpec,
    cpPrevPresent,
    cpPrevIP,
    cpPrevSpec,
    cpCommitRev,
    cpHeadMatchedAtCommit,
    cpBaselineState,
    cpBaselineIP,
    cpBaselineSpec,
    unrelatedMutated

vars == <<rev, snapPresent, snapIP, snapSpec, liveState, liveIP, liveSpec, ipLock, gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

ClusterStates == {"Absent", "Provisioning", "Running", "Deleted"}
LeaseOwners == {"Free", "Mutator", "CherryPicker", "Watchdog"}
CPPhases == {"Idle", "Scrubbed", "SimulatedPass", "RejectedConflict", "Committing", "Reconciling", "Completed", "Reverted", "Cancelled"}

Init ==
    /\ rev = 0
    /\ snapPresent = [k \in 0..MaxRevs |-> [r \in Resources |-> FALSE]]
    /\ snapIP = [k \in 0..MaxRevs |-> [r \in Resources |-> "None"]]
    /\ snapSpec = [k \in 0..MaxRevs |-> [r \in Resources |-> 0]]
    /\ liveState = [r \in Resources |-> "Absent"]
    /\ liveIP = [r \in Resources |-> "None"]
    /\ liveSpec = [r \in Resources |-> 0]
    /\ ipLock = [ip \in IPs |-> "Free"]
    /\ gitLease = "Free"
    /\ cpPhase = "Idle"
    /\ cpSnapRev = 0
    /\ cpBaseHead = 0
    /\ cpTarget = "None"
    /\ cpDesiredIP = "None"
    /\ cpDesiredSpec = 0
    /\ cpPrevPresent = FALSE
    /\ cpPrevIP = "None"
    /\ cpPrevSpec = 0
    /\ cpCommitRev = 0
    /\ cpHeadMatchedAtCommit = TRUE
    /\ cpBaselineState = [r \in Resources |-> "Absent"]
    /\ cpBaselineIP = [r \in Resources |-> "None"]
    /\ cpBaselineSpec = [r \in Resources |-> 0]
    /\ unrelatedMutated = [r \in Resources |-> FALSE]

LiveCreate(r, ip, sp) ==
    /\ gitLease = "Free"
    /\ rev < MaxRevs
    /\ ~(cpPhase \in {"Committing", "Reconciling"} /\ cpTarget = r)
    /\ liveState[r] \in {"Absent", "Deleted"}
    /\ ipLock[ip] = "Free"
    /\ LET nextRev == rev + 1 IN
       /\ rev' = nextRev
       /\ ipLock' = [ipLock EXCEPT ![ip] = r]
       /\ liveState' = [liveState EXCEPT ![r] = "Running"]
       /\ liveIP' = [liveIP EXCEPT ![r] = ip]
       /\ liveSpec' = [liveSpec EXCEPT ![r] = sp]
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = [snapPresent[rev] EXCEPT ![r] = TRUE]]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = [snapIP[rev] EXCEPT ![r] = ip]]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = [snapSpec[rev] EXCEPT ![r] = sp]]
       /\ unrelatedMutated' = IF cpPhase \in {"Committing", "Reconciling", "Completed", "Reverted"} /\ r # cpTarget
                              THEN [unrelatedMutated EXCEPT ![r] = TRUE]
                              ELSE unrelatedMutated
    /\ UNCHANGED <<gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec>>

LiveUpdateSpec(r, sp) ==
    /\ gitLease = "Free"
    /\ rev < MaxRevs
    /\ ~(cpPhase \in {"Committing", "Reconciling"} /\ cpTarget = r)
    /\ liveState[r] = "Running"
    /\ liveSpec[r] # sp
    /\ LET nextRev == rev + 1 IN
       /\ rev' = nextRev
       /\ liveSpec' = [liveSpec EXCEPT ![r] = sp]
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = snapPresent[rev]]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = snapIP[rev]]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = [snapSpec[rev] EXCEPT ![r] = sp]]
       /\ unrelatedMutated' = IF cpPhase \in {"Committing", "Reconciling", "Completed", "Reverted"} /\ r # cpTarget
                              THEN [unrelatedMutated EXCEPT ![r] = TRUE]
                              ELSE unrelatedMutated
    /\ UNCHANGED <<liveState, liveIP, ipLock, gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec>>

LiveDelete(r) ==
    /\ gitLease = "Free"
    /\ rev < MaxRevs
    /\ ~(cpPhase \in {"Committing", "Reconciling"} /\ cpTarget = r)
    /\ liveState[r] = "Running"
    /\ LET nextRev == rev + 1
           oldIP == liveIP[r]
       IN
       /\ rev' = nextRev
       /\ ipLock' = IF oldIP # "None" /\ ipLock[oldIP] = r THEN [ipLock EXCEPT ![oldIP] = "Free"] ELSE ipLock
       /\ liveState' = [liveState EXCEPT ![r] = "Deleted"]
       /\ liveIP' = [liveIP EXCEPT ![r] = "None"]
       /\ liveSpec' = [liveSpec EXCEPT ![r] = 0]
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = [snapPresent[rev] EXCEPT ![r] = FALSE]]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = [snapIP[rev] EXCEPT ![r] = "None"]]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = [snapSpec[rev] EXCEPT ![r] = 0]]
       /\ unrelatedMutated' = IF cpPhase \in {"Committing", "Reconciling", "Completed", "Reverted"} /\ r # cpTarget
                              THEN [unrelatedMutated EXCEPT ![r] = TRUE]
                              ELSE unrelatedMutated
    /\ UNCHANGED <<gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec>>

ScrubRevisionSnapshot(k, r) ==
    /\ cpPhase = "Idle"
    /\ k \in 1..rev
    /\ snapPresent[k][r] = TRUE
    /\ cpPhase' = "Scrubbed"
    /\ cpSnapRev' = k
    /\ cpBaseHead' = rev
    /\ cpTarget' = r
    /\ cpDesiredIP' = snapIP[k][r]
    /\ cpDesiredSpec' = snapSpec[k][r]
    /\ UNCHANGED <<rev, snapPresent, snapIP, snapSpec, liveState, liveIP, liveSpec, ipLock, gitLease, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

CherryPickConflictNow ==
    \/ cpDesiredIP = "None"
    \/ ipLock[cpDesiredIP] \notin {"Free", cpTarget}
    \/ (liveState[cpTarget] = "Running" /\ liveIP[cpTarget] = cpDesiredIP /\ liveSpec[cpTarget] = cpDesiredSpec)

SimulateCherryPickPass ==
    /\ cpPhase = "Scrubbed"
    /\ ~CherryPickConflictNow
    /\ cpPhase' = "SimulatedPass"
    /\ cpBaseHead' = rev
    /\ UNCHANGED <<rev, snapPresent, snapIP, snapSpec, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

SimulateCherryPickReject ==
    /\ cpPhase = "Scrubbed"
    /\ CherryPickConflictNow
    /\ cpPhase' = "RejectedConflict"
    /\ UNCHANGED <<rev, snapPresent, snapIP, snapSpec, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

RejectStaleOrConflictingCommit ==
    /\ cpPhase = "SimulatedPass"
    /\ (rev # cpBaseHead \/ CherryPickConflictNow)
    /\ cpPhase' = "RejectedConflict"
    /\ UNCHANGED <<rev, snapPresent, snapIP, snapSpec, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

CancelCherryPick ==
    /\ cpPhase \in {"Scrubbed", "SimulatedPass"}
    /\ cpPhase' = "Cancelled"
    /\ UNCHANGED <<rev, snapPresent, snapIP, snapSpec, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

BeginCherryPickCommit ==
    /\ cpPhase = "SimulatedPass"
    /\ gitLease = "Free"
    /\ rev < MaxRevs
    /\ rev = cpBaseHead
    /\ ~CherryPickConflictNow
    /\ gitLease' = "CherryPicker"
    /\ cpPhase' = "Committing"
    /\ cpHeadMatchedAtCommit' = (rev = cpBaseHead)
    /\ cpPrevPresent' = (liveState[cpTarget] = "Running")
    /\ cpPrevIP' = liveIP[cpTarget]
    /\ cpPrevSpec' = liveSpec[cpTarget]
    /\ cpBaselineState' = liveState
    /\ cpBaselineIP' = liveIP
    /\ cpBaselineSpec' = liveSpec
    /\ unrelatedMutated' = [r \in Resources |-> FALSE]
    /\ ipLock' = [ipLock EXCEPT ![cpDesiredIP] = cpTarget]
    /\ UNCHANGED <<rev, snapPresent, snapIP, snapSpec, liveState, liveIP, liveSpec, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpCommitRev>>

FinishCherryPickForwardCommit ==
    /\ cpPhase = "Committing"
    /\ gitLease = "CherryPicker"
    /\ rev < MaxRevs
    /\ LET nextRev == rev + 1
           r == cpTarget
       IN
       /\ rev' = nextRev
       /\ cpCommitRev' = nextRev
       /\ gitLease' = "Free"
       /\ cpPhase' = "Reconciling"
       /\ liveState' = [liveState EXCEPT ![r] = IF cpPrevPresent THEN "Running" ELSE "Provisioning"]
       /\ liveIP' = [liveIP EXCEPT ![r] = cpDesiredIP]
       /\ liveSpec' = [liveSpec EXCEPT ![r] = cpDesiredSpec]
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = [snapPresent[rev] EXCEPT ![r] = TRUE]]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = [snapIP[rev] EXCEPT ![r] = cpDesiredIP]]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = [snapSpec[rev] EXCEPT ![r] = cpDesiredSpec]]
    /\ UNCHANGED <<ipLock, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

CherryPickReconcileSucceeds ==
    /\ cpPhase = "Reconciling"
    /\ LET releaseOld == (cpPrevPresent /\ cpPrevIP # "None" /\ cpPrevIP # cpDesiredIP) IN
       /\ cpPhase' = "Completed"
       /\ liveState' = [liveState EXCEPT ![cpTarget] = "Running"]
       /\ ipLock' = IF releaseOld /\ ipLock[cpPrevIP] = cpTarget
                    THEN [ipLock EXCEPT ![cpPrevIP] = "Free"]
                    ELSE ipLock
    /\ UNCHANGED <<rev, snapPresent, snapIP, snapSpec, liveIP, liveSpec, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

CherryPickWatchdogRevert ==
    /\ cpPhase = "Reconciling"
    /\ gitLease = "Free"
    /\ LET r == cpTarget
           nextRev == IF rev < MaxRevs THEN rev + 1 ELSE rev
       IN
       /\ cpPhase' = "Reverted"
       /\ rev' = nextRev
       /\ IF cpPrevPresent = FALSE
          THEN /\ liveState' = [liveState EXCEPT ![r] = "Deleted"]
               /\ liveIP' = [liveIP EXCEPT ![r] = "None"]
               /\ liveSpec' = [liveSpec EXCEPT ![r] = 0]
               /\ ipLock' = IF ipLock[cpDesiredIP] = r THEN [ipLock EXCEPT ![cpDesiredIP] = "Free"] ELSE ipLock
               /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = [snapPresent[rev] EXCEPT ![r] = FALSE]]
               /\ snapIP' = [snapIP EXCEPT ![nextRev] = [snapIP[rev] EXCEPT ![r] = "None"]]
               /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = [snapSpec[rev] EXCEPT ![r] = 0]]
          ELSE /\ liveState' = [liveState EXCEPT ![r] = "Running"]
               /\ liveIP' = [liveIP EXCEPT ![r] = cpPrevIP]
               /\ liveSpec' = [liveSpec EXCEPT ![r] = cpPrevSpec]
               /\ ipLock' = IF cpPrevIP # cpDesiredIP /\ ipLock[cpDesiredIP] = r
                            THEN [ipLock EXCEPT ![cpDesiredIP] = "Free"]
                            ELSE ipLock
               /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = [snapPresent[rev] EXCEPT ![r] = TRUE]]
               /\ snapIP' = [snapIP EXCEPT ![nextRev] = [snapIP[rev] EXCEPT ![r] = cpPrevIP]]
               /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = [snapSpec[rev] EXCEPT ![r] = cpPrevSpec]]
    /\ UNCHANGED <<gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

TerminalStutter ==
    /\ gitLease = "Free"
    /\ cpPhase \in {"Idle", "RejectedConflict", "Completed", "Reverted", "Cancelled"}
    /\ UNCHANGED vars

Next ==
    \/ \E r \in Resources, ip \in IPs, sp \in Specs : LiveCreate(r, ip, sp)
    \/ \E r \in Resources, sp \in Specs : LiveUpdateSpec(r, sp)
    \/ \E r \in Resources : LiveDelete(r)
    \/ \E k \in 1..MaxRevs, r \in Resources : ScrubRevisionSnapshot(k, r)
    \/ SimulateCherryPickPass
    \/ SimulateCherryPickReject
    \/ RejectStaleOrConflictingCommit
    \/ CancelCherryPick
    \/ BeginCherryPickCommit
    \/ FinishCherryPickForwardCommit
    \/ CherryPickReconcileSucceeds
    \/ CherryPickWatchdogRevert
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ rev \in 0..MaxRevs
    /\ snapPresent \in [0..MaxRevs -> [Resources -> BOOLEAN]]
    /\ snapIP \in [0..MaxRevs -> [Resources -> IPs \cup {"None"}]]
    /\ snapSpec \in [0..MaxRevs -> [Resources -> {0} \cup Specs]]
    /\ liveState \in [Resources -> ClusterStates]
    /\ liveIP \in [Resources -> IPs \cup {"None"}]
    /\ liveSpec \in [Resources -> {0} \cup Specs]
    /\ ipLock \in [IPs -> Resources \cup {"Free"}]
    /\ gitLease \in LeaseOwners
    /\ cpPhase \in CPPhases
    /\ cpSnapRev \in 0..MaxRevs
    /\ cpBaseHead \in 0..MaxRevs
    /\ cpTarget \in Resources \cup {"None"}
    /\ cpDesiredIP \in IPs \cup {"None"}
    /\ cpDesiredSpec \in {0} \cup Specs
    /\ cpPrevPresent \in BOOLEAN
    /\ cpPrevIP \in IPs \cup {"None"}
    /\ cpPrevSpec \in {0} \cup Specs
    /\ cpCommitRev \in 0..MaxRevs
    /\ cpHeadMatchedAtCommit \in BOOLEAN

UnrelatedRunningVMUntouched ==
    /\ (cpCommitRev > 0 =>
        \A other \in Resources \ {cpTarget} :
            /\ snapPresent[cpCommitRev][other] = snapPresent[cpCommitRev - 1][other]
            /\ snapIP[cpCommitRev][other] = snapIP[cpCommitRev - 1][other]
            /\ snapSpec[cpCommitRev][other] = snapSpec[cpCommitRev - 1][other])
    /\ (cpPhase \in {"Committing", "Reconciling", "Completed", "Reverted"} =>
        \A other \in Resources \ {cpTarget} :
            (cpBaselineState[other] = "Running" /\ ~unrelatedMutated[other]) =>
                /\ liveState[other] = "Running"
                /\ liveIP[other] = cpBaselineIP[other]
                /\ liveSpec[other] = cpBaselineSpec[other]
                /\ ipLock[cpBaselineIP[other]] = other)

NoDoubleIPAllocation ==
    /\ \A ip \in IPs :
        ipLock[ip] = "Free" \/ (\E r \in Resources : ipLock[ip] = r)
    /\ \A r1, r2 \in Resources :
        (r1 # r2 /\
         liveState[r1] \in {"Provisioning", "Running"} /\
         liveState[r2] \in {"Provisioning", "Running"} /\
         liveIP[r1] # "None") =>
            liveIP[r1] # liveIP[r2]
    /\ \A r \in Resources :
        liveState[r] \in {"Provisioning", "Running"} =>
            /\ liveIP[r] \in IPs
            /\ ( ~(cpPhase = "Committing" /\ cpTarget = r) => ipLock[liveIP[r]] = r )

StaleSnapshotConflictRejected ==
    /\ cpHeadMatchedAtCommit = TRUE
    /\ (cpPhase \in {"Committing", "Reconciling"} =>
        /\ cpDesiredIP \in IPs
        /\ ipLock[cpDesiredIP] = cpTarget)
    /\ (cpPhase = "RejectedConflict" =>
        /\ gitLease # "CherryPicker"
        /\ cpCommitRev = 0)

LockReleasedOnTerminalState ==
    \A r \in Resources :
        (liveState[r] \in {"Absent", "Deleted"} /\
         ~(cpPhase \in {"Committing", "Reconciling"} /\ cpTarget = r)) =>
            /\ liveIP[r] = "None"
            /\ \A ip \in IPs : ipLock[ip] # r

====
