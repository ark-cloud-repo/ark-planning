---- MODULE GitOpsWatchdog ----
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS Resources, IPs, MaxHeartbeats, MaxSpec, MaxRevs

VARIABLES
    requests,
    ipLock,
    committedOp,
    committedSpec,
    clusterState,
    watchdogState,
    heartbeats,
    treeRev

vars == <<requests, ipLock, committedOp, committedSpec, clusterState, watchdogState, heartbeats, treeRev>>

RequestStates == {"Idle", "PreFlight", "DryRun", "Committed", "Done", "Rejected", "Reverted", "Degraded"}
Ops == {"None", "Create", "Update"}
ClusterStates == {"Absent", "Provisioning", "Running", "Degraded", "Deleted"}
WatchdogStates == {"Inactive", "Monitoring", "Restoring", "Cleared"}

Init ==
    /\ requests = [r \in Resources |-> "Idle"]
    /\ ipLock = [ip \in IPs |-> "Free"]
    /\ committedOp = [r \in Resources |-> "None"]
    /\ committedSpec = [r \in Resources |-> 0]
    /\ clusterState = [r \in Resources |-> "Absent"]
    /\ watchdogState = [r \in Resources |-> "Inactive"]
    /\ heartbeats = [r \in Resources |-> 0]
    /\ treeRev = 0

StartCreate(r, ip) ==
    /\ requests[r] = "Idle"
    /\ clusterState[r] = "Absent"
    /\ committedSpec[r] = 0
    /\ treeRev < MaxRevs
    /\ ipLock[ip] = "Free"
    /\ ipLock' = [ipLock EXCEPT ![ip] = r]
    /\ requests' = [requests EXCEPT ![r] = "PreFlight"]
    /\ committedOp' = [committedOp EXCEPT ![r] = "Create"]
    /\ UNCHANGED <<committedSpec, clusterState, watchdogState, heartbeats, treeRev>>

StartUpdate(r) ==
    /\ requests[r] \in {"Idle", "Done", "Reverted"}
    /\ clusterState[r] = "Running"
    /\ committedSpec[r] < MaxSpec
    /\ treeRev < MaxRevs
    /\ requests' = [requests EXCEPT ![r] = "PreFlight"]
    /\ committedOp' = [committedOp EXCEPT ![r] = "Update"]
    /\ UNCHANGED <<ipLock, committedSpec, clusterState, watchdogState, heartbeats, treeRev>>

PassPreFlight(r) ==
    /\ requests[r] = "PreFlight"
    /\ requests' = [requests EXCEPT ![r] = "DryRun"]
    /\ UNCHANGED <<ipLock, committedOp, committedSpec, clusterState, watchdogState, heartbeats, treeRev>>

PassDryRunAndCommit(r) ==
    /\ requests[r] = "DryRun"
    /\ treeRev < MaxRevs
    /\ requests' = [requests EXCEPT ![r] = "Committed"]
    /\ committedSpec' = [committedSpec EXCEPT ![r] = @ + 1]
    /\ clusterState' = [clusterState EXCEPT ![r] = IF committedOp[r] = "Create" THEN "Provisioning" ELSE clusterState[r]]
    /\ watchdogState' = [watchdogState EXCEPT ![r] = "Monitoring"]
    /\ heartbeats' = [heartbeats EXCEPT ![r] = 0]
    /\ treeRev' = treeRev + 1
    /\ UNCHANGED <<ipLock, committedOp>>

FailDryRun(r) ==
    /\ requests[r] \in {"PreFlight", "DryRun"}
    /\ requests' = [requests EXCEPT ![r] = "Rejected"]
    /\ ipLock' = IF committedOp[r] = "Create"
                 THEN [ip \in IPs |-> IF ipLock[ip] = r THEN "Free" ELSE ipLock[ip]]
                 ELSE ipLock
    /\ committedOp' = [committedOp EXCEPT ![r] = "None"]
    /\ UNCHANGED <<committedSpec, clusterState, watchdogState, heartbeats, treeRev>>

ImportProgressHeartbeat(r) ==
    /\ watchdogState[r] = "Monitoring"
    /\ clusterState[r] = "Provisioning"
    /\ heartbeats[r] < MaxHeartbeats
    /\ heartbeats' = [heartbeats EXCEPT ![r] = @ + 1]
    /\ UNCHANGED <<requests, ipLock, committedOp, committedSpec, clusterState, watchdogState, treeRev>>

ProvisionSucceeds(r) ==
    /\ watchdogState[r] = "Monitoring"
    /\ requests' = [requests EXCEPT ![r] = "Done"]
    /\ clusterState' = [clusterState EXCEPT ![r] = "Running"]
    /\ watchdogState' = [watchdogState EXCEPT ![r] = "Cleared"]
    /\ UNCHANGED <<ipLock, committedOp, committedSpec, heartbeats, treeRev>>

TransientPullError(r) ==
    /\ watchdogState[r] = "Monitoring"
    /\ requests' = [requests EXCEPT ![r] = "Degraded"]
    /\ clusterState' = [clusterState EXCEPT ![r] = "Degraded"]
    /\ watchdogState' = [watchdogState EXCEPT ![r] = "Cleared"]
    /\ UNCHANGED <<ipLock, committedOp, committedSpec, heartbeats, treeRev>>

FatalFailureTriggersRevert(r) ==
    /\ watchdogState[r] = "Monitoring"
    /\ watchdogState' = [watchdogState EXCEPT ![r] = "Restoring"]
    /\ UNCHANGED <<requests, ipLock, committedOp, committedSpec, clusterState, heartbeats, treeRev>>

CompleteSafeRollback(r) ==
    /\ watchdogState[r] = "Restoring"
    /\ requests' = [requests EXCEPT ![r] = "Reverted"]
    /\ watchdogState' = [watchdogState EXCEPT ![r] = "Cleared"]
    /\ treeRev' = IF treeRev < MaxRevs THEN treeRev + 1 ELSE treeRev
    /\ IF committedOp[r] = "Create"
       THEN /\ clusterState' = [clusterState EXCEPT ![r] = "Deleted"]
            /\ ipLock' = [ip \in IPs |-> IF ipLock[ip] = r THEN "Free" ELSE ipLock[ip]]
            /\ committedSpec' = [committedSpec EXCEPT ![r] = 0]
       ELSE /\ clusterState' = [clusterState EXCEPT ![r] = "Running"]
            /\ committedSpec' = [committedSpec EXCEPT ![r] = @ - 1]
            /\ ipLock' = ipLock
    /\ UNCHANGED <<committedOp, heartbeats>>

TerminalStutter ==
    /\ \A r \in Resources :
        /\ watchdogState[r] \in {"Inactive", "Cleared"}
        /\ requests[r] \notin {"PreFlight", "DryRun", "Committed"}
    /\ UNCHANGED vars

Next ==
    \/ \E r \in Resources, ip \in IPs : StartCreate(r, ip)
    \/ \E r \in Resources :
        \/ StartUpdate(r)
        \/ PassPreFlight(r)
        \/ PassDryRunAndCommit(r)
        \/ FailDryRun(r)
        \/ ImportProgressHeartbeat(r)
        \/ ProvisionSucceeds(r)
        \/ TransientPullError(r)
        \/ FatalFailureTriggersRevert(r)
        \/ CompleteSafeRollback(r)
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ requests \in [Resources -> RequestStates]
    /\ ipLock \in [IPs -> Resources \cup {"Free"}]
    /\ committedOp \in [Resources -> Ops]
    /\ committedSpec \in [Resources -> 0..MaxSpec]
    /\ clusterState \in [Resources -> ClusterStates]
    /\ watchdogState \in [Resources -> WatchdogStates]
    /\ heartbeats \in [Resources -> 0..MaxHeartbeats]
    /\ treeRev \in 0..MaxRevs

NoDoubleIPAllocation ==
    \A ip \in IPs :
        ipLock[ip] = "Free" \/ (\E r \in Resources : ipLock[ip] = r)

EachResourceAtMostOneIP ==
    \A r \in Resources, ip1 \in IPs, ip2 \in IPs :
        (ipLock[ip1] = r /\ ipLock[ip2] = r) => ip1 = ip2

RunningVMRetainsIPLock ==
    \A r \in Resources :
        clusterState[r] = "Running" => \E ip \in IPs : ipLock[ip] = r

NoZombieAfterCreateFail ==
    \A r \in Resources :
        (committedOp[r] = "Create" /\ requests[r] = "Reverted") => clusterState[r] = "Deleted"

UpdateNeverDeletesRunningVM ==
    \A r \in Resources :
        (committedOp[r] = "Update") => clusterState[r] # "Deleted"

LockReleasedOnTerminalState ==
    \A r \in Resources :
        (clusterState[r] \in {"Absent", "Deleted"} /\ requests[r] \in {"Idle", "Rejected", "Reverted"}) =>
            \A ip \in IPs : ipLock[ip] # r

====
