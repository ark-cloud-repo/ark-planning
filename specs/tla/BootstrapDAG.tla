---- MODULE BootstrapDAG ----
EXTENDS Naturals

CONSTANTS MaxRelease

VARIABLES
    stageState,
    systemRelease,
    reconciledRelease,
    infraReconcileCount,
    tenantPendingPaths

vars == <<stageState, systemRelease, reconciledRelease, infraReconcileCount, tenantPendingPaths>>

Stages == {0, 1, 2, 3}
StageStates == {"Pending", "Healthy"}

Init ==
    /\ stageState = [s \in Stages |-> "Pending"]
    /\ systemRelease = 1
    /\ reconciledRelease = 1
    /\ infraReconcileCount = 0
    /\ tenantPendingPaths = 0

PromoteStage(s) ==
    /\ stageState[s] = "Pending"
    /\ IF s = 0 THEN TRUE ELSE stageState[s - 1] = "Healthy"
    /\ stageState' = [stageState EXCEPT ![s] = "Healthy"]
    /\ UNCHANGED <<systemRelease, reconciledRelease, infraReconcileCount, tenantPendingPaths>>

BumpSystemRelease ==
    /\ stageState[3] = "Healthy"
    /\ systemRelease < MaxRelease
    /\ systemRelease' = systemRelease + 1
    /\ UNCHANGED <<stageState, reconciledRelease, infraReconcileCount, tenantPendingPaths>>

ReconcileStaticInfra ==
    /\ reconciledRelease < systemRelease
    /\ reconciledRelease' = systemRelease
    /\ infraReconcileCount' = infraReconcileCount + 1
    /\ UNCHANGED <<stageState, systemRelease, tenantPendingPaths>>

CommitTenantWorkload ==
    /\ stageState[3] = "Healthy"
    /\ tenantPendingPaths < 3
    /\ tenantPendingPaths' = tenantPendingPaths + 1
    /\ UNCHANGED <<stageState, systemRelease, reconciledRelease, infraReconcileCount>>

TargetedTenantReconcile ==
    /\ tenantPendingPaths > 0
    /\ tenantPendingPaths' = tenantPendingPaths - 1
    /\ UNCHANGED <<stageState, systemRelease, reconciledRelease, infraReconcileCount>>

Next ==
    \/ \E s \in Stages : PromoteStage(s)
    \/ BumpSystemRelease
    \/ ReconcileStaticInfra
    \/ CommitTenantWorkload
    \/ TargetedTenantReconcile

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ stageState \in [Stages -> StageStates]
    /\ systemRelease \in 1..MaxRelease
    /\ reconciledRelease \in 1..MaxRelease
    /\ infraReconcileCount \in Nat
    /\ tenantPendingPaths \in 0..3

StrictStageDependencyOrder ==
    \A s \in {1, 2, 3} : stageState[s] = "Healthy" => stageState[s - 1] = "Healthy"

StaticInfraNeverReconcilesWithoutReleaseChange ==
    infraReconcileCount <= systemRelease - 1

====
