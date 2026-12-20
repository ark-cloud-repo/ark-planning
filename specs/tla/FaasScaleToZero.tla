---- MODULE FaasScaleToZero ----
EXTENDS Naturals, FiniteSets

CONSTANTS
    MaxConcurrency,
    MaxColdStarts

VARIABLES
    activatorOnline,
    fnRegistered,
    runtimeClassName,
    resolvedHandler,
    replicas,
    k8sDesiredReplicas,
    k8sPodState,
    k8sEndpointReady,
    starting,
    stopping,
    idleEligible,
    activeCount,
    epochScaleUpCount,
    totalColdStarts,
    callerState

vars == <<
    activatorOnline,
    fnRegistered,
    runtimeClassName,
    resolvedHandler,
    replicas,
    k8sDesiredReplicas,
    k8sPodState,
    k8sEndpointReady,
    starting,
    stopping,
    idleEligible,
    activeCount,
    epochScaleUpCount,
    totalColdStarts,
    callerState
>>

Callers == {"c1", "c2", "c3"}
AllowedRuntimeClasses == {"kata", "kata-clh", "kata-qemu"}
RuntimeClassRefs == {"None", "kata", "kata-clh", "kata-qemu"}

\* Verified Talos v1.9.5 (siderolabs/kata-containers:3.3.0) constraint:
\* 10-kata-containers.part registers ONLY containerd runtime handler "kata"
\* (11-kata-qemu.part does not exist on Talos release-1.9).
TalosV195ContainerdHandlers == {"kata"}
HandlerRefs == {"None", "kata", "kata-clh", "kata-qemu"}

PodStates == {"Stopped", "Pending", "PodReady", "SandboxFailed"}

CallerStates == {
    "Idle",
    "WaitingStart",
    "WaitingStop",
    "Executing",
    "RejectedLimit",
    "FailedStart"
}

ResolveHandlerForTalosV195(rc) ==
    CASE rc = "kata" -> "kata"
      [] rc = "kata-clh" -> "kata"
      [] rc = "kata-qemu" -> "kata"
      [] OTHER -> "None"

ExecutingCallers ==
    {c \in Callers : callerState[c] = "Executing"}

WaitingStartCallers ==
    {c \in Callers : callerState[c] = "WaitingStart"}

WaitingStopCallers ==
    {c \in Callers : callerState[c] = "WaitingStop"}

Init ==
    /\ activatorOnline = TRUE
    /\ fnRegistered = FALSE
    /\ runtimeClassName = "None"
    /\ resolvedHandler = "None"
    /\ replicas = 0
    /\ k8sDesiredReplicas = 0
    /\ k8sPodState = "Stopped"
    /\ k8sEndpointReady = FALSE
    /\ starting = FALSE
    /\ stopping = FALSE
    /\ idleEligible = FALSE
    /\ activeCount = 0
    /\ epochScaleUpCount = 0
    /\ totalColdStarts = 0
    /\ callerState = [c \in Callers |-> "Idle"]

\* 1. Create / Update ArkFunction CR + Service + 0-replica Deployment in ark-plugins.
RegisterFunction(rc) ==
    /\ activatorOnline = TRUE
    /\ rc \in AllowedRuntimeClasses
    /\ ~starting
    /\ ~stopping
    /\ activeCount = 0
    /\ WaitingStartCallers = {}
    /\ WaitingStopCallers = {}
    /\ fnRegistered' = TRUE
    /\ runtimeClassName' = rc
    /\ resolvedHandler' = ResolveHandlerForTalosV195(rc)
    /\ UNCHANGED <<
        activatorOnline, replicas, k8sDesiredReplicas, k8sPodState,
        k8sEndpointReady, starting, stopping, idleEligible, activeCount,
        epochScaleUpCount, totalColdStarts, callerState
       >>

\* 2. Delete ArkFunction CR (fenced when idle; guarantees zero leaked Deployment/Pod/Endpoint).
DeleteFunction ==
    /\ activatorOnline = TRUE
    /\ fnRegistered = TRUE
    /\ activeCount = 0
    /\ ~starting
    /\ ~stopping
    /\ WaitingStartCallers = {}
    /\ WaitingStopCallers = {}
    /\ fnRegistered' = FALSE
    /\ runtimeClassName' = "None"
    /\ resolvedHandler' = "None"
    /\ replicas' = 0
    /\ k8sDesiredReplicas' = 0
    /\ k8sPodState' = "Stopped"
    /\ k8sEndpointReady' = FALSE
    /\ idleEligible' = FALSE
    /\ epochScaleUpCount' = 0
    /\ UNCHANGED <<
        activatorOnline, starting, stopping, activeCount, totalColdStarts,
        callerState
       >>

\* 3. Cold-start 0 -> 1 coalescing:
\* 3a. First caller initiates detached activator-owned 0 -> 1 Deployment scale-up.
InitiateColdStart(c) ==
    /\ activatorOnline = TRUE
    /\ fnRegistered = TRUE
    /\ callerState[c] = "Idle"
    /\ ~stopping
    /\ replicas = 0
    /\ ~starting
    /\ totalColdStarts < MaxColdStarts
    /\ starting' = TRUE
    /\ k8sDesiredReplicas' = 1
    /\ k8sPodState' = "Pending"
    /\ k8sEndpointReady' = FALSE
    /\ idleEligible' = FALSE
    /\ epochScaleUpCount' = 1
    /\ totalColdStarts' = totalColdStarts + 1
    /\ callerState' = [callerState EXCEPT ![c] = "WaitingStart"]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, stopping, activeCount
       >>

\* 3b. Concurrent callers coalesce onto startCh without issuing duplicate scale patches.
CoalesceOnColdStart(c) ==
    /\ activatorOnline = TRUE
    /\ fnRegistered = TRUE
    /\ callerState[c] = "Idle"
    /\ ~stopping
    /\ replicas = 0
    /\ starting = TRUE
    /\ callerState' = [callerState EXCEPT ![c] = "WaitingStart"]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,
        stopping, idleEligible, activeCount, epochScaleUpCount, totalColdStarts
       >>

\* 3c. Initiating or following caller cancels its own HTTP request mid-cold-start;
\* detached cold-start context continues safely for remaining waiters.
CancelWaitingStartCaller(c) ==
    /\ activatorOnline = TRUE
    /\ callerState[c] = "WaitingStart"
    /\ callerState' = [callerState EXCEPT ![c] = "Idle"]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,
        stopping, idleEligible, activeCount, epochScaleUpCount, totalColdStarts
       >>

\* 4. Two-step Kubernetes Kata MicroVM readiness (PodReady -> EndpointSlice Ready & Activator Publish):
K8sPodBecomesReady ==
    /\ k8sDesiredReplicas = 1
    /\ k8sPodState = "Pending"
    /\ resolvedHandler \in TalosV195ContainerdHandlers
    /\ k8sPodState' = "PodReady"
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sEndpointReady, starting, stopping,
        idleEligible, activeCount, epochScaleUpCount, totalColdStarts,
        callerState
       >>

PublishReadyEndpoint ==
    /\ activatorOnline = TRUE
    /\ starting = TRUE
    /\ k8sDesiredReplicas = 1
    /\ k8sPodState = "PodReady"
    /\ resolvedHandler \in TalosV195ContainerdHandlers
    /\ k8sEndpointReady' = TRUE
    /\ replicas' = 1
    /\ starting' = FALSE
    /\ idleEligible' = FALSE
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        k8sDesiredReplicas, k8sPodState, stopping, activeCount,
        epochScaleUpCount, totalColdStarts, callerState
       >>

K8sPodSandboxFail ==
    /\ k8sDesiredReplicas = 1
    /\ k8sPodState = "Pending"
    /\ k8sPodState' = "SandboxFailed"
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sEndpointReady, starting, stopping,
        idleEligible, activeCount, epochScaleUpCount, totalColdStarts,
        callerState
       >>

\* Pod readiness timeout or sandbox failure: rolls Deployment back to 0 so no MicroVM leaks!
K8sPodStartTimeoutOrFail ==
    /\ activatorOnline = TRUE
    /\ starting = TRUE
    /\ k8sDesiredReplicas = 1
    /\ k8sPodState \in {"Pending", "PodReady", "SandboxFailed"}
    /\ ~k8sEndpointReady
    /\ starting' = FALSE
    /\ replicas' = 0
    /\ k8sDesiredReplicas' = 0
    /\ k8sPodState' = "Stopped"
    /\ k8sEndpointReady' = FALSE
    /\ idleEligible' = FALSE
    /\ epochScaleUpCount' = 0
    /\ callerState' = [c \in Callers |->
        IF callerState[c] = "WaitingStart" THEN "FailedStart" ELSE callerState[c]]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        stopping, activeCount, totalColdStarts
       >>

\* 5. Warm slot acquisition, MaxConcurrency enforcement, and request completion.
AcquireWarmSlot(c) ==
    /\ activatorOnline = TRUE
    /\ fnRegistered = TRUE
    /\ callerState[c] \in {"Idle", "WaitingStart"}
    /\ ~starting
    /\ ~stopping
    /\ replicas = 1
    /\ k8sPodState = "PodReady"
    /\ k8sEndpointReady = TRUE
    /\ activeCount < MaxConcurrency
    /\ activeCount' = activeCount + 1
    /\ idleEligible' = FALSE
    /\ callerState' = [callerState EXCEPT ![c] = "Executing"]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,
        stopping, epochScaleUpCount, totalColdStarts
       >>

RejectAtMaxConcurrency(c) ==
    /\ activatorOnline = TRUE
    /\ fnRegistered = TRUE
    /\ callerState[c] \in {"Idle", "WaitingStart"}
    /\ ~starting
    /\ ~stopping
    /\ replicas = 1
    /\ k8sPodState = "PodReady"
    /\ k8sEndpointReady = TRUE
    /\ activeCount >= MaxConcurrency
    /\ callerState' = [callerState EXCEPT ![c] = "RejectedLimit"]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,
        stopping, idleEligible, activeCount, epochScaleUpCount, totalColdStarts
       >>

FinishExecution(c) ==
    /\ activatorOnline = TRUE
    /\ callerState[c] = "Executing"
    /\ activeCount > 0
    /\ activeCount' = activeCount - 1
    /\ idleEligible' = FALSE
    /\ callerState' = [callerState EXCEPT ![c] = "Idle"]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,
        stopping, epochScaleUpCount, totalColdStarts
       >>

ResetTerminalCaller(c) ==
    /\ callerState[c] \in {"RejectedLimit", "FailedStart"}
    /\ callerState' = [callerState EXCEPT ![c] = "Idle"]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,
        stopping, idleEligible, activeCount, epochScaleUpCount, totalColdStarts
       >>

\* 6. Idle TTL expiry & 1 -> 0 scale-to-zero sweep vs incoming caller race.
AdvanceIdleTimer ==
    /\ activatorOnline = TRUE
    /\ fnRegistered = TRUE
    /\ replicas = 1
    /\ k8sPodState = "PodReady"
    /\ k8sEndpointReady = TRUE
    /\ activeCount = 0
    /\ WaitingStartCallers = {}
    /\ ~starting
    /\ ~stopping
    /\ ~idleEligible
    /\ idleEligible' = TRUE
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,
        stopping, activeCount, epochScaleUpCount, totalColdStarts, callerState
       >>

BeginIdleSweep ==
    /\ activatorOnline = TRUE
    /\ fnRegistered = TRUE
    /\ replicas = 1
    /\ activeCount = 0
    /\ WaitingStartCallers = {}
    /\ ~starting
    /\ ~stopping
    /\ idleEligible = TRUE
    /\ stopping' = TRUE
    /\ k8sDesiredReplicas' = 0
    /\ k8sEndpointReady' = FALSE
    /\ idleEligible' = FALSE
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sPodState, starting, activeCount, epochScaleUpCount,
        totalColdStarts, callerState
       >>

WaitOnInFlightStop(c) ==
    /\ activatorOnline = TRUE
    /\ fnRegistered = TRUE
    /\ callerState[c] = "Idle"
    /\ stopping = TRUE
    /\ callerState' = [callerState EXCEPT ![c] = "WaitingStop"]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,
        stopping, idleEligible, activeCount, epochScaleUpCount, totalColdStarts
       >>

CompleteIdleSweep ==
    /\ activatorOnline = TRUE
    /\ stopping = TRUE
    /\ k8sDesiredReplicas = 0
    /\ stopping' = FALSE
    /\ replicas' = 0
    /\ k8sPodState' = "Stopped"
    /\ k8sEndpointReady' = FALSE
    /\ epochScaleUpCount' = 0
    /\ callerState' = [c \in Callers |->
        IF callerState[c] = "WaitingStop" THEN "Idle" ELSE callerState[c]]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        k8sDesiredReplicas, starting, idleEligible, activeCount, totalColdStarts
       >>

FailIdleSweep ==
    /\ activatorOnline = TRUE
    /\ stopping = TRUE
    /\ k8sPodState = "PodReady"
    /\ stopping' = FALSE
    /\ k8sDesiredReplicas' = 1
    /\ k8sEndpointReady' = TRUE
    /\ replicas' = 1
    /\ callerState' = [c \in Callers |->
        IF callerState[c] = "WaitingStop" THEN "Idle" ELSE callerState[c]]
    /\ UNCHANGED <<
        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,
        k8sPodState, starting, idleEligible, activeCount, epochScaleUpCount,
        totalColdStarts
       >>

\* 7. Activator pod crash & K8s cluster rehydration (prevents leaked MicroVMs after activator restart).
CrashActivator ==
    /\ activatorOnline = TRUE
    /\ activatorOnline' = FALSE
    /\ starting' = FALSE
    /\ stopping' = FALSE
    /\ idleEligible' = FALSE
    /\ activeCount' = 0
    /\ callerState' = [c \in Callers |-> "Idle"]
    /\ UNCHANGED <<
        fnRegistered, runtimeClassName, resolvedHandler, replicas,
        k8sDesiredReplicas, k8sPodState, k8sEndpointReady, epochScaleUpCount,
        totalColdStarts
       >>

RehydrateActivatorFromK8s ==
    /\ activatorOnline = FALSE
    /\ LET isReady == (fnRegistered /\ k8sDesiredReplicas = 1 /\ k8sPodState = "PodReady")
       IN /\ activatorOnline' = TRUE
          /\ replicas' = IF isReady THEN 1 ELSE 0
          /\ k8sDesiredReplicas' = IF isReady THEN 1 ELSE 0
          /\ k8sPodState' = IF isReady THEN "PodReady" ELSE "Stopped"
          /\ k8sEndpointReady' = isReady
          /\ epochScaleUpCount' = IF isReady THEN 1 ELSE 0
          /\ UNCHANGED <<
              fnRegistered, runtimeClassName, resolvedHandler, starting,
              stopping, idleEligible, activeCount, totalColdStarts, callerState
             >>

Next ==
    \/ \E rc \in AllowedRuntimeClasses : RegisterFunction(rc)
    \/ DeleteFunction
    \/ \E c \in Callers : InitiateColdStart(c)
    \/ \E c \in Callers : CoalesceOnColdStart(c)
    \/ \E c \in Callers : CancelWaitingStartCaller(c)
    \/ K8sPodBecomesReady
    \/ PublishReadyEndpoint
    \/ K8sPodSandboxFail
    \/ K8sPodStartTimeoutOrFail
    \/ \E c \in Callers : AcquireWarmSlot(c)
    \/ \E c \in Callers : RejectAtMaxConcurrency(c)
    \/ \E c \in Callers : FinishExecution(c)
    \/ \E c \in Callers : ResetTerminalCaller(c)
    \/ AdvanceIdleTimer
    \/ BeginIdleSweep
    \/ \E c \in Callers : WaitOnInFlightStop(c)
    \/ CompleteIdleSweep
    \/ FailIdleSweep
    \/ CrashActivator
    \/ RehydrateActivatorFromK8s

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ activatorOnline \in BOOLEAN
    /\ fnRegistered \in BOOLEAN
    /\ runtimeClassName \in RuntimeClassRefs
    /\ resolvedHandler \in HandlerRefs
    /\ replicas \in 0..1
    /\ k8sDesiredReplicas \in 0..1
    /\ k8sPodState \in PodStates
    /\ k8sEndpointReady \in BOOLEAN
    /\ starting \in BOOLEAN
    /\ stopping \in BOOLEAN
    /\ idleEligible \in BOOLEAN
    /\ activeCount \in 0..MaxConcurrency
    /\ epochScaleUpCount \in 0..2
    /\ totalColdStarts \in 0..MaxColdStarts
    /\ callerState \in [Callers -> CallerStates]

ColdStartCoalescingSingleScaleUp ==
    /\ epochScaleUpCount <= 1
    /\ replicas <= 1
    /\ k8sDesiredReplicas <= 1
    /\ (starting => (activatorOnline /\ epochScaleUpCount = 1 /\ k8sDesiredReplicas = 1 /\ replicas = 0 /\ ~stopping))

MaxConcurrencyEnforced ==
    /\ activeCount <= MaxConcurrency
    /\ activeCount = Cardinality(ExecutingCallers)

ActiveExecutionRequiresReadyMicroVm ==
    activeCount > 0 =>
        (activatorOnline = TRUE
         /\ fnRegistered = TRUE
         /\ replicas = 1
         /\ k8sDesiredReplicas = 1
         /\ k8sPodState = "PodReady"
         /\ k8sEndpointReady = TRUE
         /\ ~starting
         /\ ~stopping)

NeverSweepWhileActiveOrStarting ==
    stopping => (activatorOnline /\ activeCount = 0 /\ ~starting /\ WaitingStartCallers = {})

NoOrphanMicroVmOnFailureOrZero ==
    /\ ((activatorOnline /\ ~starting /\ ~stopping) =>
            (k8sDesiredReplicas = replicas
             /\ (replicas = 0 => (k8sPodState = "Stopped" /\ ~k8sEndpointReady))
             /\ (replicas = 1 => (k8sPodState = "PodReady" /\ k8sEndpointReady))))
    /\ (~fnRegistered =>
            (replicas = 0
             /\ k8sDesiredReplicas = 0
             /\ k8sPodState = "Stopped"
             /\ ~k8sEndpointReady
             /\ activeCount = 0))

TalosV195KataHandlerCompatibility ==
    /\ (fnRegistered =>
            (runtimeClassName \in AllowedRuntimeClasses
             /\ resolvedHandler \in TalosV195ContainerdHandlers))
    /\ (k8sPodState = "PodReady" => resolvedHandler \in TalosV195ContainerdHandlers)

====
