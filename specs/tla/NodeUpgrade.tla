---- MODULE NodeUpgrade ----
EXTENDS Naturals

CONSTANTS SingleNode, MaxVMs, MaxPods

VARIABLES
    phase,
    userConfirmed,
    runningVMs,
    runningPods,
    slotActive,
    healthStatus

vars == <<phase, userConfirmed, runningVMs, runningPods, slotActive, healthStatus>>

Phases == {
    "Idle",
    "AwaitingConfirm",
    "MigratingVMs",
    "DrainingVMs",
    "QuiescingPods",
    "RebootingAB",
    "HealthChecking",
    "Restoring",
    "RolledBack",
    "Done"
}

Init ==
    /\ phase = "Idle"
    /\ userConfirmed = FALSE
    /\ runningVMs = MaxVMs
    /\ runningPods = MaxPods
    /\ slotActive = "A"
    /\ healthStatus = "Unknown"

RequestUpgrade ==
    /\ phase = "Idle"
    /\ phase' = IF SingleNode THEN "AwaitingConfirm" ELSE "MigratingVMs"
    /\ UNCHANGED <<userConfirmed, runningVMs, runningPods, slotActive, healthStatus>>

ConfirmSingleNodeShutdown ==
    /\ phase = "AwaitingConfirm"
    /\ SingleNode = TRUE
    /\ userConfirmed' = TRUE
    /\ phase' = "DrainingVMs"
    /\ UNCHANGED <<runningVMs, runningPods, slotActive, healthStatus>>

ShutdownNextVM ==
    /\ phase = "DrainingVMs"
    /\ runningVMs > 0
    /\ runningVMs' = runningVMs - 1
    /\ UNCHANGED <<phase, userConfirmed, runningPods, slotActive, healthStatus>>

FinishVMShutdown ==
    /\ phase = "DrainingVMs"
    /\ runningVMs = 0
    /\ phase' = "QuiescingPods"
    /\ UNCHANGED <<userConfirmed, runningVMs, runningPods, slotActive, healthStatus>>

QuiesceNextPod ==
    /\ phase = "QuiescingPods"
    /\ runningPods > 0
    /\ runningPods' = runningPods - 1
    /\ UNCHANGED <<phase, userConfirmed, runningVMs, slotActive, healthStatus>>

StartSingleNodeReboot ==
    /\ phase = "QuiescingPods"
    /\ runningPods = 0
    /\ phase' = "RebootingAB"
    /\ slotActive' = IF slotActive = "A" THEN "B" ELSE "A"
    /\ UNCHANGED <<userConfirmed, runningVMs, runningPods, healthStatus>>

FinishMultiNodeMigrate ==
    /\ phase = "MigratingVMs"
    /\ SingleNode = FALSE
    /\ runningVMs' = 0
    /\ phase' = "RebootingAB"
    /\ slotActive' = IF slotActive = "A" THEN "B" ELSE "A"
    /\ UNCHANGED <<userConfirmed, runningPods, healthStatus>>

EnterHealthCheck ==
    /\ phase = "RebootingAB"
    /\ phase' = "HealthChecking"
    /\ UNCHANGED <<userConfirmed, runningVMs, runningPods, slotActive, healthStatus>>

HealthPasses ==
    /\ phase = "HealthChecking"
    /\ healthStatus' = "Healthy"
    /\ phase' = "Restoring"
    /\ UNCHANGED <<userConfirmed, runningVMs, runningPods, slotActive>>

HealthFailsTriggersRollback ==
    /\ phase = "HealthChecking"
    /\ healthStatus' = "Unhealthy"
    /\ slotActive' = IF slotActive = "A" THEN "B" ELSE "A"
    /\ phase' = "RolledBack"
    /\ UNCHANGED <<userConfirmed, runningVMs, runningPods>>

CompleteRestore ==
    /\ phase = "Restoring"
    /\ runningPods' = MaxPods
    /\ runningVMs' = MaxVMs
    /\ phase' = "Done"
    /\ UNCHANGED <<userConfirmed, slotActive, healthStatus>>

TerminalStutter ==
    /\ phase \in {"Done", "RolledBack"}
    /\ UNCHANGED vars

Next ==
    \/ RequestUpgrade
    \/ ConfirmSingleNodeShutdown
    \/ ShutdownNextVM
    \/ FinishVMShutdown
    \/ QuiesceNextPod
    \/ StartSingleNodeReboot
    \/ FinishMultiNodeMigrate
    \/ EnterHealthCheck
    \/ HealthPasses
    \/ HealthFailsTriggersRollback
    \/ CompleteRestore
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in Phases
    /\ userConfirmed \in BOOLEAN
    /\ runningVMs \in 0..MaxVMs
    /\ runningPods \in 0..MaxPods
    /\ slotActive \in {"A", "B"}
    /\ healthStatus \in {"Unknown", "Healthy", "Unhealthy"}

SingleNodeRequiresUserConfirm ==
    (SingleNode /\ phase \in {"DrainingVMs", "QuiescingPods", "RebootingAB", "HealthChecking", "Restoring", "Done"})
        => userConfirmed = TRUE

AllVMsStoppedBeforeSingleNodeReboot ==
    (SingleNode /\ phase \in {"RebootingAB", "HealthChecking"}) => runningVMs = 0

PodsQuiescedBeforeSingleNodeReboot ==
    (SingleNode /\ phase \in {"RebootingAB", "HealthChecking"}) => runningPods = 0

FailedHealthCheckTriggersABRollback ==
    (healthStatus = "Unhealthy") => phase = "RolledBack"

====
