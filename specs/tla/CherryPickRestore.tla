---- MODULE CherryPickRestore ----
EXTENDS Integers, FiniteSets

CONSTANTS Resources, IPs, Specs, MaxRevs

VARIABLES
    rev,
    commitCount,
    desiredPresent,
    desiredIP,
    desiredSpec,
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
    cpRollbackRev,
    cpHeadMatchedAtCommit,
    cpBaselineState,
    cpBaselineIP,
    cpBaselineSpec,
    unrelatedMutated,
    crashUsed,
    cpCompetingClaimChecked

vars == <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

ClusterStates == {"Absent", "Provisioning", "Running", "Deleting", "Deleted"}
LeaseOwners == {"Free", "CherryPicker"}
CPPhases == {
    "Idle", "Scrubbed", "SimulatedPass", "LeaseHeld",
    "CommittedUnwatched", "CrashedUnwatched", "Reconciling",
    "RollingBackRuntime",
    "RejectedConflict", "RejectedStaleHead", "Aborted",
    "Completed", "RolledBack", "Cancelled"
}

CPNeedsRollbackRev == cpPhase \in {"CommittedUnwatched", "CrashedUnwatched", "Reconciling"}
CPActiveOnTarget(r) == cpPhase \in {"LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Reconciling", "RollingBackRuntime"} /\ cpTarget = r
LiveRevBudgetOK == rev + 1 + (IF CPNeedsRollbackRev THEN 1 ELSE 0) <= MaxRevs

Init ==
    /\ rev = 0
    /\ commitCount = 0
    /\ desiredPresent = [r \in Resources |-> FALSE]
    /\ desiredIP = [r \in Resources |-> "None"]
    /\ desiredSpec = [r \in Resources |-> 0]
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
    /\ cpRollbackRev = 0
    /\ cpHeadMatchedAtCommit = TRUE
    /\ cpBaselineState = [r \in Resources |-> "Absent"]
    /\ cpBaselineIP = [r \in Resources |-> "None"]
    /\ cpBaselineSpec = [r \in Resources |-> 0]
    /\ unrelatedMutated = [r \in Resources |-> FALSE]
    /\ crashUsed = FALSE
    /\ cpCompetingClaimChecked = FALSE

LiveCreate(r, ip, sp) ==
    /\ cpPhase # "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ LiveRevBudgetOK
    /\ ~CPActiveOnTarget(r)
    /\ liveState[r] \in {"Absent", "Deleted"}
    /\ desiredPresent[r] = FALSE
    /\ ipLock[ip] = "Free"
    /\ LET nextRev == rev + 1
           nextP == [desiredPresent EXCEPT ![r] = TRUE]
           nextI == [desiredIP EXCEPT ![r] = ip]
           nextS == [desiredSpec EXCEPT ![r] = sp]
       IN
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ desiredPresent' = nextP
       /\ desiredIP' = nextI
       /\ desiredSpec' = nextS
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
       /\ unrelatedMutated' = IF cpPhase \in {"LeaseHeld", "CommittedUnwatched", "Reconciling", "RollingBackRuntime", "Completed", "RolledBack"} /\ r # cpTarget
                              THEN [unrelatedMutated EXCEPT ![r] = TRUE]
                              ELSE unrelatedMutated
    /\ UNCHANGED <<gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, crashUsed, cpCompetingClaimChecked>>

LiveUpdateSpec(r, sp) ==
    /\ cpPhase # "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ LiveRevBudgetOK
    /\ ~CPActiveOnTarget(r)
    /\ liveState[r] = "Running"
    /\ desiredPresent[r] = TRUE
    /\ liveIP[r] = desiredIP[r]
    /\ liveSpec[r] # sp
    /\ LET nextRev == rev + 1
           nextP == desiredPresent
           nextI == desiredIP
           nextS == [desiredSpec EXCEPT ![r] = sp]
       IN
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ desiredSpec' = nextS
       /\ liveSpec' = [liveSpec EXCEPT ![r] = sp]
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = nextP]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = nextI]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = nextS]
       /\ firstSnapPresent' = [firstSnapPresent EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextP ELSE firstSnapPresent[nextRev]]
       /\ firstSnapIP' = [firstSnapIP EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextI ELSE firstSnapIP[nextRev]]
       /\ firstSnapSpec' = [firstSnapSpec EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextS ELSE firstSnapSpec[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
       /\ unrelatedMutated' = IF cpPhase \in {"LeaseHeld", "CommittedUnwatched", "Reconciling", "RollingBackRuntime", "Completed", "RolledBack"} /\ r # cpTarget
                              THEN [unrelatedMutated EXCEPT ![r] = TRUE]
                              ELSE unrelatedMutated
    /\ UNCHANGED <<desiredPresent, desiredIP, liveState, liveIP, ipLock, gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, crashUsed, cpCompetingClaimChecked>>

LiveDelete(r) ==
    /\ cpPhase # "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ LiveRevBudgetOK
    /\ ~CPActiveOnTarget(r)
    /\ liveState[r] = "Running"
    /\ desiredPresent[r] = TRUE
    /\ liveIP[r] = desiredIP[r]
    /\ LET nextRev == rev + 1
           oldIP == liveIP[r]
           nextP == [desiredPresent EXCEPT ![r] = FALSE]
           nextI == [desiredIP EXCEPT ![r] = "None"]
           nextS == [desiredSpec EXCEPT ![r] = 0]
       IN
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ desiredPresent' = nextP
       /\ desiredIP' = nextI
       /\ desiredSpec' = nextS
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
       /\ unrelatedMutated' = IF cpPhase \in {"LeaseHeld", "CommittedUnwatched", "Reconciling", "RollingBackRuntime", "Completed", "RolledBack"} /\ r # cpTarget
                              THEN [unrelatedMutated EXCEPT ![r] = TRUE]
                              ELSE unrelatedMutated
    /\ UNCHANGED <<gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, crashUsed, cpCompetingClaimChecked>>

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
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

CherryPickConflictNow ==
    \/ cpDesiredIP = "None"
    \/ ipLock[cpDesiredIP] \notin {"Free", cpTarget}
    \/ (liveState[cpTarget] = "Running" /\ liveIP[cpTarget] = cpDesiredIP /\ liveSpec[cpTarget] = cpDesiredSpec)

SimulateCherryPickPass ==
    /\ cpPhase = "Scrubbed"
    /\ ~CherryPickConflictNow
    /\ cpPhase' = "SimulatedPass"
    /\ cpBaseHead' = rev
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

SimulateCherryPickReject ==
    /\ cpPhase = "Scrubbed"
    /\ CherryPickConflictNow
    /\ cpPhase' = "RejectedConflict"
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

RejectCherryPickPreLeaseConflict ==
    /\ cpPhase = "SimulatedPass"
    /\ CherryPickConflictNow
    /\ cpPhase' = "RejectedConflict"
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

CancelCherryPick ==
    /\ cpPhase \in {"Scrubbed", "SimulatedPass"}
    /\ cpPhase' = "Cancelled"
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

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
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, crashUsed, cpCompetingClaimChecked>>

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
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

AbortGitCommitFailure ==
    /\ cpPhase = "LeaseHeld"
    /\ gitLease = "CherryPicker"
    /\ gitLease' = "Free"
    /\ ipLock' = IF cpClaimedNewIP # "None" /\ ipLock[cpClaimedNewIP] = cpTarget
                 THEN [ipLock EXCEPT ![cpClaimedNewIP] = "Free"]
                 ELSE ipLock
    /\ cpClaimedNewIP' = "None"
    /\ cpPhase' = "Aborted"
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

CommitCherryPickUnderLease ==
    /\ cpPhase = "LeaseHeld"
    /\ gitLease = "CherryPicker"
    /\ cpBaseHead >= 0
    /\ rev = cpBaseHead
    /\ rev + 2 <= MaxRevs
    /\ LET nextRev == rev + 1
           r == cpTarget
           nextP == [desiredPresent EXCEPT ![r] = TRUE]
           nextI == [desiredIP EXCEPT ![r] = cpDesiredIP]
           nextS == [desiredSpec EXCEPT ![r] = cpDesiredSpec]
       IN
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ cpCommitRev' = nextRev
       /\ cpHeadMatchedAtCommit' = (rev = cpBaseHead)
       /\ gitLease' = "Free"
       /\ cpPhase' = "CommittedUnwatched"
       /\ desiredPresent' = nextP
       /\ desiredIP' = nextI
       /\ desiredSpec' = nextS
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = nextP]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = nextI]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = nextS]
       /\ firstSnapPresent' = [firstSnapPresent EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextP ELSE firstSnapPresent[nextRev]]
       /\ firstSnapIP' = [firstSnapIP EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextI ELSE firstSnapIP[nextRev]]
       /\ firstSnapSpec' = [firstSnapSpec EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextS ELSE firstSnapSpec[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
    /\ UNCHANGED <<liveState, liveIP, liveSpec, ipLock, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpRollbackRev, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

ObservePriorPodDeleteDuringCherryPickHandoff ==
    /\ cpPhase = "CommittedUnwatched"
    /\ cpPrevPresent = TRUE
    /\ liveIP[cpTarget] # "None"
    /\ liveState' = [liveState EXCEPT ![cpTarget] = "Deleted"]
    /\ liveIP' = [liveIP EXCEPT ![cpTarget] = "None"]
    /\ liveSpec' = [liveSpec EXCEPT ![cpTarget] = 0]
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, ipLock, gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

AttemptCompetingIPClaimDuringCherryPickHandoff(r, ip) ==
    /\ cpPhase = "CommittedUnwatched"
    /\ cpCompetingClaimChecked = FALSE
    /\ r \in Resources \ {cpTarget}
    /\ liveState[r] \in {"Absent", "Deleted"}
    /\ desiredPresent[r] = FALSE
    /\ ip \in IPs
    /\ (ip = cpDesiredIP \/ (cpPrevPresent /\ ip = cpPrevIP))
    /\ cpCompetingClaimChecked' = TRUE
    /\ ipLock' = IF ipLock[ip] = "Free" THEN [ipLock EXCEPT ![ip] = r] ELSE ipLock
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

RegisterCherryPickWatchdog ==
    /\ cpPhase = "CommittedUnwatched"
    /\ cpPhase' = "Reconciling"
    /\ cpCompetingClaimChecked' = FALSE
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed>>

PostCommitCrashBeforeWatchdog ==
    /\ crashUsed = FALSE
    /\ gitLease = "Free"
    /\ cpPhase = "CommittedUnwatched"
    /\ crashUsed' = TRUE
    /\ cpCompetingClaimChecked' = FALSE
    /\ cpPhase' = "CrashedUnwatched"
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated>>

PostCommitCrashRecover ==
    /\ cpPhase = "CrashedUnwatched"
    /\ gitLease = "Free"
    /\ cpPhase' = "Reconciling"
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, liveState, liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

ObserveCandidatePodAttachedNewIP ==
    /\ cpPhase = "Reconciling"
    /\ (liveIP[cpTarget] # cpDesiredIP \/ liveSpec[cpTarget] # cpDesiredSpec)
    /\ liveState' = [liveState EXCEPT ![cpTarget] = IF cpPrevPresent THEN "Running" ELSE "Provisioning"]
    /\ liveIP' = [liveIP EXCEPT ![cpTarget] = cpDesiredIP]
    /\ liveSpec' = [liveSpec EXCEPT ![cpTarget] = cpDesiredSpec]
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, ipLock, gitLease, cpPhase, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

ObserveCherryPickCutover ==
    /\ cpPhase = "Reconciling"
    /\ LET r == cpTarget
           releaseOld == (cpPrevPresent /\ cpPrevIP # "None" /\ cpPrevIP # cpDesiredIP)
       IN
       /\ cpPhase' = "Completed"
       /\ cpClaimedNewIP' = "None"
       /\ liveState' = [liveState EXCEPT ![r] = "Running"]
       /\ liveIP' = [liveIP EXCEPT ![r] = cpDesiredIP]
       /\ liveSpec' = [liveSpec EXCEPT ![r] = cpDesiredSpec]
       /\ ipLock' = IF releaseOld /\ ipLock[cpPrevIP] = r
                    THEN [ipLock EXCEPT ![cpPrevIP] = "Free"]
                    ELSE ipLock
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

CherryPickWatchdogRevert ==
    /\ cpPhase = "Reconciling"
    /\ gitLease = "Free"
    /\ rev < MaxRevs
    /\ LET r == cpTarget
           nextRev == rev + 1
           nextP == [desiredPresent EXCEPT ![r] = cpPrevPresent]
           nextI == [desiredIP EXCEPT ![r] = IF cpPrevPresent THEN cpPrevIP ELSE "None"]
           nextS == [desiredSpec EXCEPT ![r] = IF cpPrevPresent THEN cpPrevSpec ELSE 0]
       IN
       /\ cpPhase' = "RollingBackRuntime"
       /\ rev' = nextRev
       /\ commitCount' = commitCount + 1
       /\ cpRollbackRev' = nextRev
       /\ desiredPresent' = nextP
       /\ desiredIP' = nextI
       /\ desiredSpec' = nextS
       /\ snapPresent' = [snapPresent EXCEPT ![nextRev] = nextP]
       /\ snapIP' = [snapIP EXCEPT ![nextRev] = nextI]
       /\ snapSpec' = [snapSpec EXCEPT ![nextRev] = nextS]
       /\ firstSnapPresent' = [firstSnapPresent EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextP ELSE firstSnapPresent[nextRev]]
       /\ firstSnapIP' = [firstSnapIP EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextI ELSE firstSnapIP[nextRev]]
       /\ firstSnapSpec' = [firstSnapSpec EXCEPT ![nextRev] = IF ~snapRecorded[nextRev] THEN nextS ELSE firstSnapSpec[nextRev]]
       /\ snapRecorded' = [snapRecorded EXCEPT ![nextRev] = TRUE]
       /\ liveState' = [liveState EXCEPT ![r] =
            IF cpPrevPresent = FALSE /\ liveIP[r] # "None"
            THEN "Deleting"
            ELSE liveState[r]]
    /\ UNCHANGED <<liveIP, liveSpec, ipLock, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpClaimedNewIP, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

ObserveRollbackCutoverOrStop ==
    /\ cpPhase = "RollingBackRuntime"
    /\ LET r == cpTarget
           restoredIP == IF cpPrevPresent THEN cpPrevIP ELSE "None"
       IN
       /\ cpPhase' = "RolledBack"
       /\ ipLock' = IF cpClaimedNewIP # "None" /\ cpClaimedNewIP # restoredIP /\ ipLock[cpClaimedNewIP] = r
                    THEN [ipLock EXCEPT ![cpClaimedNewIP] = "Free"]
                    ELSE ipLock
       /\ cpClaimedNewIP' = "None"
       /\ IF cpPrevPresent = FALSE
          THEN /\ liveState' = [liveState EXCEPT ![r] = "Deleted"]
               /\ liveIP' = [liveIP EXCEPT ![r] = "None"]
               /\ liveSpec' = [liveSpec EXCEPT ![r] = 0]
          ELSE /\ liveState' = [liveState EXCEPT ![r] = "Running"]
               /\ liveIP' = [liveIP EXCEPT ![r] = cpPrevIP]
               /\ liveSpec' = [liveSpec EXCEPT ![r] = cpPrevSpec]
    /\ UNCHANGED <<rev, commitCount, desiredPresent, desiredIP, desiredSpec, snapPresent, snapIP, snapSpec, firstSnapPresent, firstSnapIP, firstSnapSpec, snapRecorded, gitLease, cpSnapRev, cpBaseHead, cpTarget, cpDesiredIP, cpDesiredSpec, cpPrevPresent, cpPrevIP, cpPrevSpec, cpCommitRev, cpRollbackRev, cpHeadMatchedAtCommit, cpBaselineState, cpBaselineIP, cpBaselineSpec, unrelatedMutated, crashUsed, cpCompetingClaimChecked>>

TerminalStutter ==
    /\ gitLease = "Free"
    /\ cpPhase \in {"Idle", "RejectedConflict", "RejectedStaleHead", "Aborted", "Completed", "RolledBack", "Cancelled"}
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
    \/ ObservePriorPodDeleteDuringCherryPickHandoff
    \/ \E r \in Resources, ip \in IPs : AttemptCompetingIPClaimDuringCherryPickHandoff(r, ip)
    \/ RegisterCherryPickWatchdog
    \/ PostCommitCrashBeforeWatchdog
    \/ PostCommitCrashRecover
    \/ ObserveCandidatePodAttachedNewIP
    \/ ObserveCherryPickCutover
    \/ CherryPickWatchdogRevert
    \/ ObserveRollbackCutoverOrStop
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ rev \in 0..MaxRevs
    /\ commitCount \in 0..MaxRevs
    /\ desiredPresent \in [Resources -> BOOLEAN]
    /\ desiredIP \in [Resources -> IPs \cup {"None"}]
    /\ desiredSpec \in [Resources -> {0} \cup Specs]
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
    /\ cpRollbackRev \in 0..MaxRevs
    /\ cpHeadMatchedAtCommit \in BOOLEAN
    /\ crashUsed \in BOOLEAN
    /\ cpCompetingClaimChecked \in BOOLEAN

UnrelatedRunningVMUntouched ==
    /\ (cpCommitRev > 0 =>
        \A other \in Resources \ {cpTarget} :
            /\ snapPresent[cpCommitRev][other] = snapPresent[cpCommitRev - 1][other]
            /\ snapIP[cpCommitRev][other] = snapIP[cpCommitRev - 1][other]
            /\ snapSpec[cpCommitRev][other] = snapSpec[cpCommitRev - 1][other])
    /\ (cpRollbackRev > 0 =>
        /\ snapPresent[cpRollbackRev][cpTarget] = cpPrevPresent
        /\ snapIP[cpRollbackRev][cpTarget] = (IF cpPrevPresent THEN cpPrevIP ELSE "None")
        /\ snapSpec[cpRollbackRev][cpTarget] = (IF cpPrevPresent THEN cpPrevSpec ELSE 0)
        /\ \A other \in Resources \ {cpTarget} :
            /\ snapPresent[cpRollbackRev][other] = snapPresent[cpRollbackRev - 1][other]
            /\ snapIP[cpRollbackRev][other] = snapIP[cpRollbackRev - 1][other]
            /\ snapSpec[cpRollbackRev][other] = snapSpec[cpRollbackRev - 1][other])
    /\ (cpPhase \in {"LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Reconciling", "RollingBackRuntime", "Completed", "RolledBack"} =>
        \A other \in Resources \ {cpTarget} :
            (cpBaselineState[other] = "Running" /\ ~unrelatedMutated[other]) =>
                /\ liveState[other] = "Running"
                /\ liveIP[other] = cpBaselineIP[other]
                /\ liveSpec[other] = cpBaselineSpec[other]
                /\ ipLock[cpBaselineIP[other]] = other)

NoDoubleIPAllocation ==
    /\ \A ip \in IPs :
        ipLock[ip] = "Free" \/ (\E r \in Resources : ipLock[ip] = r)
    /\ \A r \in Resources :
        liveState[r] \in {"Provisioning", "Running", "Deleting"} =>
            /\ liveIP[r] \in IPs
            /\ ipLock[liveIP[r]] = r
    /\ \A r \in Resources :
        liveIP[r] # "None" =>
            /\ liveIP[r] \in IPs
            /\ ipLock[liveIP[r]] = r
    /\ \A r \in Resources :
        desiredPresent[r] = TRUE =>
            /\ desiredIP[r] \in IPs
            /\ ipLock[desiredIP[r]] = r
    /\ \A r1, r2 \in Resources :
        (r1 # r2 /\ liveIP[r1] # "None" /\ liveIP[r2] # "None") =>
            liveIP[r1] # liveIP[r2]
    /\ \A r1, r2 \in Resources :
        (r1 # r2 /\ liveIP[r1] # "None" /\ desiredIP[r2] # "None") =>
            liveIP[r1] # desiredIP[r2]
    /\ \A r1, r2 \in Resources :
        (r1 # r2 /\ desiredIP[r1] # "None" /\ desiredIP[r2] # "None") =>
            desiredIP[r1] # desiredIP[r2]
    /\ (cpPhase \in {"LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Reconciling"} =>
        /\ cpDesiredIP \in IPs
        /\ ipLock[cpDesiredIP] = cpTarget
        /\ (cpPrevPresent =>
            /\ cpPrevIP \in IPs
            /\ ipLock[cpPrevIP] = cpTarget))
    /\ (cpPhase = "RollingBackRuntime" /\ cpPrevPresent =>
        /\ cpPrevIP \in IPs
        /\ ipLock[cpPrevIP] = cpTarget)

StaleSnapshotConflictRejected ==
    /\ cpHeadMatchedAtCommit = TRUE
    /\ (cpCommitRev > 0 =>
        /\ cpBaseHead >= 0
        /\ cpCommitRev = cpBaseHead + 1)
    /\ (cpPhase \in {"LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Reconciling", "RollingBackRuntime", "Completed", "RolledBack"} =>
        cpBaseHead >= 0)
    /\ (cpPhase \in {"LeaseHeld", "CommittedUnwatched", "CrashedUnwatched", "Reconciling"} =>
        /\ cpDesiredIP \in IPs
        /\ ipLock[cpDesiredIP] = cpTarget
        /\ (cpPrevPresent =>
            /\ cpPrevIP \in IPs
            /\ ipLock[cpPrevIP] = cpTarget))
    /\ (cpPhase \in {"RejectedConflict", "RejectedStaleHead", "Aborted"} =>
        /\ gitLease # "CherryPicker"
        /\ cpClaimedNewIP = "None"
        /\ cpCommitRev = 0)

HistoricalSnapshotsImmutable ==
    /\ rev = commitCount
    /\ desiredPresent = snapPresent[rev]
    /\ desiredIP = snapIP[rev]
    /\ desiredSpec = snapSpec[rev]
    /\ \A k \in 0..rev :
        /\ snapRecorded[k] = TRUE
        /\ snapPresent[k] = firstSnapPresent[k]
        /\ snapIP[k] = firstSnapIP[k]
        /\ snapSpec[k] = firstSnapSpec[k]

LockReleasedOnTerminalState ==
    /\ \A r \in Resources :
        (liveState[r] \in {"Absent", "Deleted"} /\ ~CPActiveOnTarget(r)) =>
            /\ liveIP[r] = "None"
            /\ desiredPresent[r] = FALSE
            /\ desiredIP[r] = "None"
            /\ \A ip \in IPs : ipLock[ip] # r
    /\ \A r \in Resources :
        (liveState[r] = "Running" /\ ~CPActiveOnTarget(r)) =>
            /\ desiredPresent[r] = TRUE
            /\ liveIP[r] = desiredIP[r]
            /\ \A ip \in IPs : (ipLock[ip] = r <=> ip = liveIP[r])

====
