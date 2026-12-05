---- MODULE CherryPickRestore ----
EXTENDS Integers, FiniteSets

CONSTANTS Resources, IPs, Specs, MaxRevs

VARIABLES
    rev,
    commitCount,
    snapPresent,
    snapIP,
    snapSpec,
    firstSnapPresent,
    firstSnapIP,
    firstSnapSpec,
    snapRecorded,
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
    cpClaimedNewIP,
    cpPrevPresent,
    cpPrevIP,
    cpPrevSpec,
    cpCommitRev,
    cpHeadMatchedAtCommit,
    cpBaselineState,
    cpBaselineIP,
    cpBaselineSpec,
    unrelatedMutated,
    crashUsed

vars == <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

ClusterStates == {"Absent", "Provisioning", "Running", "Deleted"}
LeaseOwners == {"Free", "CherryPicker"}
CPPhases == {
    "Idle", "Scrubbed", "SimulatedPass", "LeaseHeld",
    "CommittedUnwatched", "CrashedUnwatched", "Reconciling",
    "RejectedConflict", "RejectedStaleHead", "Aborted",
    "Completed", "Reverted", "Cancelled"
}

CPCommittedInFlight == cpPhase \in {"CommittedUnwatched", "CrashedUnwatched", "Reconciling"}
CPActiveOnTarget(r) == cpPhase \in {"LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Reconciling"} /\ cpTarget = r
LiveRevBudgetOK == rev + 1 + (IF CPCommittedInFlight THEN 1 ELSE 0) <= MaxRevs

Init ==
    /\ rev = 0
    /\ commitCount = 0
    /\ snapPresent = [k \in 0..MaxRevs |-> [r \in Resources |-> FALSE]]
    /\ snapIP = [k \in 0..MaxRevs |-> [r \in Resources |-> "None"]]
    /\ snapSpec = [k \in 0..MaxRevs |-> [r \in Resources |-> 0]]
    /\ firstSnapPresent = [k \in 0..MaxRevs |-> [r \in Resources |-> FALSE]]
    /\ firstSnapIP = [k \in 0..MaxRevs |-> [r \in Resources |-> "None"]]
    /\ firstSnapSpec = [k \in 0..MaxRevs |-> [r \in Resources |-> 0]]
    /\ snapRecorded = [k \in 0..MaxRevs |-> (k = 0)]
    /\ liveState = [r \in Resources |-> "Absent"]
    /\ liveIP = [r \in Resources |-> "None"]
    /\ liveSpec = [r \in Resources |-> 0]
    /\ ipLock = [ip \in IPs |-> "Free"]
    /\ gitLease = "Free"
    /\ cpPhase = "Idle"
    /\ cpSnapRev = 0
    /\ cpBaseHead = -1
    /\ cpTarget = "None"
    /\ cpDesiredIP = "None"
    /\ cpDesiredSpec = 0
    /\ cpClaimedNewIP = "None"
    /\ cpPrevPresent = FALSE
    /\ cpPrevIP = "None"
    /\ cpPrevSpec = 0
    /\ cpCommitRev = 0
    /\ cpHeadMatchedAtCommit = TRUE
    /\ cpBaselineState = [r \in Resources |-> "Absent"]
    /\ cpBaselineIP = [r \in Resources |-> "None"]
    /\ cpBaselineSpec = [r \in Resources |-> 0]
    /\ unrelatedMutated = [r \in Resources |-> FALSE]
    /\ crashUsed = FALSE

LiveCreate(r, ip, sp) ==
    /\ cpPhase # "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ LiveRevBudgetOK
    /\ ~CPActiveOnTarget(r)
    /\ liveState[r] \in {"Absent", "Deleted"}
    /\ ipLock[ip] = "Free"
    /\ LET nextRev == rev + 1
           nextP == [snapPresent[rev] EXCEPT ![r] = TRUE]
           nextI == [snapIP[rev] EXCEPT ![r] = ip]
           nextS == [snapSpec[rev] EXCEPT ![r] = sp]
       IN
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ ipLock' = [ipLock EXCEPT ![ip] = r]
       /\ liveState' = [liveState EXCEPT ![r] = "Running"]
       /\ liveIP' = [liveIP EXCEPT ![r] = ip]
       /\ liveSpec' = [liveSpec EXCEPT ![r] = sp]
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = nextP]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = nextI]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = nextS]
       /\ firstSnapPresent' = [firstSnapPresent EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextP ELSE firstSnapPresent[nextRev]]
       /\ firstSnapIP' = [firstSnapIP EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextI ELSE firstSnapIP[nextRev]]
       /\ firstSnapSpec' = [firstSnapSpec EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextS ELSE firstSnapSpec[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
       /\ unrelatedMutated' = IF cpPhase \in {"LeaseHeld", "CommittedUnwatched", "Reconciling", "Completed", "Reverted"} /\ r # cpTarget
                              THEN [unrelatedMutated EXCEPT ![r] = TRUE]
                              ELSE unrelatedMutated
    /\ UNCHANGED <<gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, crashUsed>>

LiveUpdateSpec(r, sp) ==
    /\ cpPhase # "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ LiveRevBudgetOK
    /\ ~CPActiveOnTarget(r)
    /\ liveState[r] = "Running"
    /\ liveSpec[r] # sp
    /\ LET nextRev == rev + 1
           nextP == snapPresent[rev]
           nextI == snapIP[rev]
           nextS == [snapSpec[rev] EXCEPT ![r] = sp]
       IN
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ liveSpec' = [liveSpec EXCEPT ![r] = sp]
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = nextP]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = nextI]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = nextS]
       /\ firstSnapPresent' = [firstSnapPresent EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextP ELSE firstSnapPresent[nextRev]]
       /\ firstSnapIP' = [firstSnapIP EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextI ELSE firstSnapIP[nextRev]]
       /\ firstSnapSpec' = [firstSnapSpec EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextS ELSE firstSnapSpec[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
       /\ unrelatedMutated' = IF cpPhase \in {"LeaseHeld", "CommittedUnwatched", "Reconciling", "Completed", "Reverted"} /\ r # cpTarget
                              THEN [unrelatedMutated EXCEPT ![r] = TRUE]
                              ELSE unrelatedMutated
    /\ UNCHANGED <<liveState, liveIP, ipLock, gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, crashUsed>>

LiveDelete(r) ==
    /\ cpPhase # "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ LiveRevBudgetOK
    /\ ~CPActiveOnTarget(r)
    /\ liveState[r] = "Running"
    /\ LET nextRev == rev + 1
           oldIP == liveIP[r]
           nextP == [snapPresent[rev] EXCEPT ![r] = FALSE]
           nextI == [snapIP[rev] EXCEPT ![r] = "None"]
           nextS == [snapSpec[rev] EXCEPT ![r] = 0]
       IN
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ ipLock' = IF oldIP # "None" /\ ipLock[oldIP] = r THEN [ipLock EXCEPT ![oldIP] = "Free"] ELSE ipLock
       /\ liveState' = [liveState EXCEPT ![r] = "Deleted"]
       /\ liveIP' = [liveIP EXCEPT ![r] = "None"]
       /\ liveSpec' = [liveSpec EXCEPT ![r] = 0]
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = nextP]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = nextI]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = nextS]
       /\ firstSnapPresent' = [firstSnapPresent EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextP ELSE firstSnapPresent[nextRev]]
       /\ firstSnapIP' = [firstSnapIP EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextI ELSE firstSnapIP[nextRev]]
       /\ firstSnapSpec' = [firstSnapSpec EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextS ELSE firstSnapSpec[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
       /\ unrelatedMutated' = IF cpPhase \in {"LeaseHeld", "CommittedUnwatched", "Reconciling", "Completed", "Reverted"} /\ r # cpTarget
                              THEN [unrelatedMutated EXCEPT ![r] = TRUE]
                              ELSE unrelatedMutated
    /\ UNCHANGED <<gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, crashUsed>>

ScrubRevisionSnapshot(k, r) ==
    /\ cpPhase = "Idle"
    /\ k \in 1..rev
    /\ snapPresent[k][r] = TRUE
    /\ cpPhase' = "Scrubbed"
    /\ cpSnapRev' = k
    /\ cpBaseHead' = -1
    /\ cpTarget' = r
    /\ cpDesiredIP' = snapIP[k][r]
    /\ cpDesiredSpec' = snapSpec[k][r]
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

CherryPickConflictNow ==
    \/ cpDesiredIP = "None"
    \/ ipLock[cpDesiredIP] \notin {"Free", cpTarget}
    \/ (liveState[cpTarget] = "Running" /\ liveIP[cpTarget] = cpDesiredIP /\ liveSpec[cpTarget] = cpDesiredSpec)

SimulateCherryPickPass ==
    /\ cpPhase = "Scrubbed"
    /\ ~CherryPickConflictNow
    /\ cpPhase' = "SimulatedPass"
    /\ cpBaseHead' = rev
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

SimulateCherryPickReject ==
    /\ cpPhase = "Scrubbed"
    /\ CherryPickConflictNow
    /\ cpPhase' = "RejectedConflict"
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

RejectCherryPickPreLeaseConflict ==
    /\ cpPhase = "SimulatedPass"
    /\ CherryPickConflictNow
    /\ cpPhase' = "RejectedConflict"
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

CancelCherryPick ==
    /\ cpPhase \in {"Scrubbed", "SimulatedPass"}
    /\ cpPhase' = "Cancelled"
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

AcquireCherryPickLockAndLease ==
    /\ cpPhase = "SimulatedPass"
    /\ cpBaseHead >= 0
    /\ gitLease = "Free"
    /\ ~CherryPickConflictNow
    /\ LET newlyClaimed == IF ipLock[cpDesiredIP] = "Free" THEN cpDesiredIP ELSE "None" IN
       /\ gitLease' = "CherryPicker"
       /\ cpPhase' = "LeaseHeld"
       /\ cpClaimedNewIP' = newlyClaimed
       /\ ipLock' = [ipLock EXCEPT ![cpDesiredIP] = cpTarget]
       /\ cpPrevPresent' = (liveState[cpTarget] = "Running")
       /\ cpPrevIP' = liveIP[cpTarget]
       /\ cpPrevSpec' = liveSpec[cpTarget]
       /\ cpBaselineState' = liveState
       /\ cpBaselineIP' = liveIP
       /\ cpBaselineSpec' = liveSpec
       /\ unrelatedMutated' = [r \in Resources |-> FALSE]
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpCommitRev, cpHeadMatchedAtCommit, crashUsed>>

RejectStaleHeadUnderLease ==
    /\ cpPhase = "LeaseHeld"
    /\ gitLease = "CherryPicker"
    /\ rev # cpBaseHead
    /\ gitLease' = "Free"
    /\ ipLock' = IF cpClaimedNewIP # "None" /\ ipLock[cpClaimedNewIP] = cpTarget
                 THEN [ipLock EXCEPT ![cpClaimedNewIP] = "Free"]
                 ELSE ipLock
    /\ cpClaimedNewIP' = "None"
    /\ cpPhase' = "RejectedStaleHead"
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

AbortGitCommitFailure ==
    /\ cpPhase = "LeaseHeld"
    /\ gitLease = "CherryPicker"
    /\ gitLease' = "Free"
    /\ ipLock' = IF cpClaimedNewIP # "None" /\ ipLock[cpClaimedNewIP] = cpTarget
                 THEN [ipLock EXCEPT ![cpClaimedNewIP] = "Free"]
                 ELSE ipLock
    /\ cpClaimedNewIP' = "None"
    /\ cpPhase' = "Aborted"
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

CommitCherryPickUnderLease ==
    /\ cpPhase = "LeaseHeld"
    /\ gitLease = "CherryPicker"
    /\ cpBaseHead >= 0
    /\ rev = cpBaseHead
    /\ rev + 2 <= MaxRevs
    /\ LET nextRev == rev + 1
           r == cpTarget
           nextP == [snapPresent[rev] EXCEPT ![r] = TRUE]
           nextI == [snapIP[rev] EXCEPT ![r] = cpDesiredIP]
           nextS == [snapSpec[rev] EXCEPT ![r] = cpDesiredSpec]
       IN
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ cpCommitRev' = nextRev
       /\ cpHeadMatchedAtCommit' = (rev = cpBaseHead)
       /\ gitLease' = "Free"
       /\ cpPhase' = "CommittedUnwatched"
       /\ liveState' = [liveState EXCEPT ![r] = IF cpPrevPresent THEN "Running" ELSE "Provisioning"]
       /\ liveIP' = [liveIP EXCEPT ![r] = cpDesiredIP]
       /\ liveSpec' = [liveSpec EXCEPT ![r] = cpDesiredSpec]
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = nextP]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = nextI]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = nextS]
       /\ firstSnapPresent' = [firstSnapPresent EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextP ELSE firstSnapPresent[nextRev]]
       /\ firstSnapIP' = [firstSnapIP EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextI ELSE firstSnapIP[nextRev]]
       /\ firstSnapSpec' = [firstSnapSpec EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextS ELSE firstSnapSpec[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
    /\ UNCHANGED <<ipLock, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

RegisterCherryPickWatchdog ==
    /\ cpPhase = "CommittedUnwatched"
    /\ cpPhase' = "Reconciling"
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

PostCommitCrashBeforeWatchdog ==
    /\ crashUsed = FALSE
    /\ gitLease = "Free"
    /\ cpPhase = "CommittedUnwatched"
    /\ crashUsed' = TRUE
    /\ cpPhase' = "CrashedUnwatched"
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

PostCommitCrashRecover ==
    /\ cpPhase = "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ cpPhase' = "Reconciling"
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

CherryPickReconcileSucceeds ==
    /\ cpPhase = "Reconciling"
    /\ LET releaseOld == (cpPrevPresent /\ cpPrevIP # "None" /\ cpPrevIP # cpDesiredIP) IN
       /\ cpPhase' = "Completed"
       /\ cpClaimedNewIP' = "None"
       /\ liveState' = [liveState EXCEPT ![cpTarget] = "Running"]
       /\ ipLock' = IF releaseOld /\ ipLock[cpPrevIP] = cpTarget
                    THEN [ipLock EXCEPT ![cpPrevIP] = "Free"]
                    ELSE ipLock
    /\ UNCHANGED <<rev, commitCount, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveIP, liveSpec, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

CherryPickWatchdogRevert ==
    /\ cpPhase = "Reconciling"
    /\ gitLease = "Free"
    /\ rev < MaxRevs
    /\ LET r == cpTarget
           nextRev == rev + 1
           nextP == [snapPresent[rev] EXCEPT ![r] = cpPrevPresent]
           nextI == [snapIP[rev] EXCEPT ![r] = IF cpPrevPresent THEN cpPrevIP ELSE "None"]
           nextS == [snapSpec[rev] EXCEPT ![r] = IF cpPrevPresent THEN cpPrevSpec ELSE 0]
       IN
       /\ cpPhase' = "Reverted"
       /\ cpClaimedNewIP' = "None"
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = nextP]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = nextI]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = nextS]
       /\ firstSnapPresent' = [firstSnapPresent EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextP ELSE firstSnapPresent[nextRev]]
       /\ firstSnapIP' = [firstSnapIP EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextI ELSE firstSnapIP[nextRev]]
       /\ firstSnapSpec' = [firstSnapSpec EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextS ELSE firstSnapSpec[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
       /\ IF cpPrevPresent = FALSE
          THEN /\ liveState' = [liveState EXCEPT ![r] = "Deleted"]
               /\ liveIP' = [liveIP EXCEPT ![r] = "None"]
               /\ liveSpec' = [liveSpec EXCEPT ![r] = 0]
               /\ ipLock' = IF ipLock[cpDesiredIP] = r THEN [ipLock EXCEPT ![cpDesiredIP] = "Free"] ELSE ipLock
          ELSE /\ liveState' = [liveState EXCEPT ![r] = "Running"]
               /\ liveIP' = [liveIP EXCEPT ![r] = cpPrevIP]
               /\ liveSpec' = [liveSpec EXCEPT ![r] = cpPrevSpec]
               /\ ipLock' = IF cpPrevIP # cpDesiredIP /\ ipLock[cpDesiredIP] = r
                            THEN [ipLock EXCEPT ![cpDesiredIP] = "Free"]
                            ELSE ipLock
    /\ UNCHANGED <<gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

TerminalStutter ==
    /\ gitLease = "Free"
    /\ cpPhase \in {"Idle", "RejectedConflict", "RejectedStaleHead", "Aborted", "Completed", "Reverted", "Cancelled"}
    /\ UNCHANGED vars

Next ==
    \/ \E r \in Resources, ip \in IPs, sp \in Specs : LiveCreate(r, ip, sp)
    \/ \E r \in Resources, sp \in Specs : LiveUpdateSpec(r, sp)
    \/ \E r \in Resources : LiveDelete(r)
    \/ \E k \in 1..MaxRevs, r \in Resources : ScrubRevisionSnapshot(k, r)
    \/ SimulateCherryPickPass
    \/ SimulateCherryPickReject
    \/ RejectCherryPickPreLeaseConflict
    \/ CancelCherryPick
    \/ AcquireCherryPickLockAndLease
    \/ RejectStaleHeadUnderLease
    \/ AbortGitCommitFailure
    \/ CommitCherryPickUnderLease
    \/ RegisterCherryPickWatchdog
    \/ PostCommitCrashBeforeWatchdog
    \/ PostCommitCrashRecover
    \/ CherryPickReconcileSucceeds
    \/ CherryPickWatchdogRevert
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ rev \in 0..MaxRevs
    /\ commitCount \in 0..MaxRevs
    /\ snapPresent \in [0..MaxRevs -> [Resources -> BOOLEAN]]
    /\ snapIP \in [0..MaxRevs -> [Resources -> IPs \cup {"None"}]]
    /\ snapSpec \in [0..MaxRevs -> [Resources -> {0} \cup Specs]]
    /\ firstSnapPresent \in [0..MaxRevs -> [Resources -> BOOLEAN]]
    /\ firstSnapIP \in [0..MaxRevs -> [Resources -> IPs \cup {"None"}]]
    /\ firstSnapSpec \in [0..MaxRevs -> [Resources -> {0} \cup Specs]]
    /\ snapRecorded \in [0..MaxRevs -> BOOLEAN]
    /\ liveState \in [Resources -> ClusterStates]
    /\ liveIP \in [Resources -> IPs \cup {"None"}]
    /\ liveSpec \in [Resources -> {0} \cup Specs]
    /\ ipLock \in [IPs -> Resources \cup {"Free"}]
    /\ gitLease \in LeaseOwners
    /\ cpPhase \in CPPhases
    /\ cpSnapRev \in 0..MaxRevs
    /\ cpBaseHead \in (-1)..MaxRevs
    /\ cpTarget \in Resources \cup {"None"}
    /\ cpDesiredIP \in IPs \cup {"None"}
    /\ cpDesiredSpec \in {0} \cup Specs
    /\ cpClaimedNewIP \in IPs \cup {"None"}
    /\ cpPrevPresent \in BOOLEAN
    /\ cpPrevIP \in IPs \cup {"None"}
    /\ cpPrevSpec \in {0} \cup Specs
    /\ cpCommitRev \in 0..MaxRevs
    /\ cpHeadMatchedAtCommit \in BOOLEAN
    /\ crashUsed \in BOOLEAN

UnrelatedRunningVMUntouched ==
    /\ (cpCommitRev > 0 =>
        \A other \in Resources \ {cpTarget} :
            /\ snapPresent[cpCommitRev][other] = snapPresent[cpCommitRev - 1][other]
            /\ snapIP[cpCommitRev][other] = snapIP[cpCommitRev - 1][other]
            /\ snapSpec[cpCommitRev][other] = snapSpec[cpCommitRev - 1][other])
    /\ (cpPhase \in {"LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Reconciling", "Completed", "Reverted"} =>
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
            /\ ipLock[liveIP[r]] = r

StaleSnapshotConflictRejected ==
    /\ cpHeadMatchedAtCommit = TRUE
    /\ (cpCommitRev > 0 =>
        /\ cpBaseHead >= 0
        /\ cpCommitRev = cpBaseHead + 1)
    /\ (cpPhase \in {"LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Reconciling", "Completed", "Reverted"} =>
        cpBaseHead >= 0)
    /\ (cpPhase \in {"LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Reconciling"} =>
        /\ cpDesiredIP \in IPs
        /\ ipLock[cpDesiredIP] = cpTarget)
    /\ (cpPhase \in {"RejectedConflict", "RejectedStaleHead", "Aborted"} =>
        /\ gitLease # "CherryPicker"
        /\ cpClaimedNewIP = "None"
        /\ cpCommitRev = 0)

HistoricalSnapshotsImmutable ==
    /\ rev = commitCount
    /\ \A k \in 0..rev :
        /\ snapRecorded[k] = TRUE
        /\ snapPresent[k] = firstSnapPresent[k]
        /\ snapIP[k] = firstSnapIP[k]
        /\ snapSpec[k] = firstSnapSpec[k]

LockReleasedOnTerminalState ==
    /\ \A r \in Resources :
        (liveState[r] \in {"Absent", "Deleted"} /\ ~CPActiveOnTarget(r)) =>
            /\ liveIP[r] = "None"
            /\ \A ip \in IPs : ipLock[ip] # r
    /\ \A r \in Resources :
        (liveState[r] = "Running" /\ ~CPActiveOnTarget(r)) =>
            \A ip \in IPs : (ipLock[ip] = r => ip = liveIP[r])

====
