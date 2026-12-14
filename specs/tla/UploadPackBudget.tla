---- MODULE UploadPackBudget ----
EXTENDS Naturals, FiniteSets

VARIABLES
    phase,
    outcome,
    hasSlot,
    held,
    slotsUsed,
    budgetUsed,
    slotRelCount,
    budgetRelCount

vars == <<phase, outcome, hasSlot, held, slotsUsed, budgetUsed, slotRelCount, budgetRelCount>>

Reqs == {"r1", "r2", "r3"}
MaxSlots == 2
BudgetCap == 3
MaxReqUnits == 2

ActivePhases == {"HoldingSlot", "Reserving", "Streaming", "Closing"}
TerminalPhases == {"Done", "RejectedBusy", "RejectedBudget", "Canceled", "FailedWrite"}
Phases == {"Idle"} \cup ActivePhases \cup TerminalPhases
Outcomes == {"None", "Done", "RejectedBudget", "Canceled", "FailedWrite"}

ActiveSlots == Cardinality({r \in Reqs : hasSlot[r]})
SumHeld == held["r1"] + held["r2"] + held["r3"]

Init ==
    /\ phase = [r \in Reqs |-> "Idle"]
    /\ outcome = [r \in Reqs |-> "None"]
    /\ hasSlot = [r \in Reqs |-> FALSE]
    /\ held = [r \in Reqs |-> 0]
    /\ slotsUsed = 0
    /\ budgetUsed = 0
    /\ slotRelCount = [r \in Reqs |-> 0]
    /\ budgetRelCount = [r \in Reqs |-> 0]

AcquireSlot(r) ==
    /\ phase[r] = "Idle"
    /\ ~hasSlot[r]
    /\ held[r] = 0
    /\ slotsUsed < MaxSlots
    /\ phase' = [phase EXCEPT ![r] = "HoldingSlot"]
    /\ outcome' = [outcome EXCEPT ![r] = "None"]
    /\ hasSlot' = [hasSlot EXCEPT ![r] = TRUE]
    /\ slotsUsed' = slotsUsed + 1
    /\ slotRelCount' = [slotRelCount EXCEPT ![r] = 0]
    /\ budgetRelCount' = [budgetRelCount EXCEPT ![r] = 0]
    /\ UNCHANGED <<held, budgetUsed>>

RejectSlotBusy(r) ==
    /\ phase[r] = "Idle"
    /\ ~hasSlot[r]
    /\ held[r] = 0
    /\ slotsUsed = MaxSlots
    /\ phase' = [phase EXCEPT ![r] = "RejectedBusy"]
    /\ outcome' = [outcome EXCEPT ![r] = "None"]
    /\ slotRelCount' = [slotRelCount EXCEPT ![r] = 0]
    /\ budgetRelCount' = [budgetRelCount EXCEPT ![r] = 0]
    /\ UNCHANGED <<hasSlot, held, slotsUsed, budgetUsed>>

CancelWaiting(r) ==
    /\ phase[r] = "Idle"
    /\ ~hasSlot[r]
    /\ held[r] = 0
    /\ phase' = [phase EXCEPT ![r] = "Canceled"]
    /\ outcome' = [outcome EXCEPT ![r] = "Canceled"]
    /\ UNCHANGED <<hasSlot, held, slotsUsed, budgetUsed, slotRelCount, budgetRelCount>>

ReserveUnit(r) ==
    /\ phase[r] \in {"HoldingSlot", "Reserving"}
    /\ hasSlot[r]
    /\ held[r] < MaxReqUnits
    /\ budgetUsed + 1 <= BudgetCap
    /\ phase' = [phase EXCEPT ![r] = "Reserving"]
    /\ held' = [held EXCEPT ![r] = @ + 1]
    /\ budgetUsed' = budgetUsed + 1
    /\ UNCHANGED <<outcome, hasSlot, slotsUsed, slotRelCount, budgetRelCount>>

BudgetRejected(r) ==
    /\ phase[r] \in {"HoldingSlot", "Reserving"}
    /\ hasSlot[r]
    /\ held[r] < MaxReqUnits
    /\ budgetUsed + 1 > BudgetCap
    /\ phase' = [phase EXCEPT ![r] = "Closing"]
    /\ outcome' = [outcome EXCEPT ![r] = "RejectedBudget"]
    /\ UNCHANGED <<hasSlot, held, slotsUsed, budgetUsed, slotRelCount, budgetRelCount>>

StartStreaming(r) ==
    /\ phase[r] = "Reserving"
    /\ hasSlot[r]
    /\ held[r] > 0
    /\ phase' = [phase EXCEPT ![r] = "Streaming"]
    /\ UNCHANGED <<outcome, hasSlot, held, slotsUsed, budgetUsed, slotRelCount, budgetRelCount>>

BeginCloseDone(r) ==
    /\ phase[r] \in {"HoldingSlot", "Streaming"}
    /\ hasSlot[r]
    /\ phase' = [phase EXCEPT ![r] = "Closing"]
    /\ outcome' = [outcome EXCEPT ![r] = "Done"]
    /\ UNCHANGED <<hasSlot, held, slotsUsed, budgetUsed, slotRelCount, budgetRelCount>>

BeginCloseCancel(r) ==
    /\ phase[r] \in {"HoldingSlot", "Reserving", "Streaming"}
    /\ hasSlot[r]
    /\ phase' = [phase EXCEPT ![r] = "Closing"]
    /\ outcome' = [outcome EXCEPT ![r] = "Canceled"]
    /\ UNCHANGED <<hasSlot, held, slotsUsed, budgetUsed, slotRelCount, budgetRelCount>>

BeginCloseWriteFail(r) ==
    /\ phase[r] = "Streaming"
    /\ hasSlot[r]
    /\ phase' = [phase EXCEPT ![r] = "Closing"]
    /\ outcome' = [outcome EXCEPT ![r] = "FailedWrite"]
    /\ UNCHANGED <<hasSlot, held, slotsUsed, budgetUsed, slotRelCount, budgetRelCount>>

ReleaseBudget(r) ==
    /\ phase[r] = "Closing"
    /\ hasSlot[r]
    /\ held[r] > 0
    /\ budgetRelCount[r] = 0
    /\ budgetUsed' = budgetUsed - held[r]
    /\ held' = [held EXCEPT ![r] = 0]
    /\ budgetRelCount' = [budgetRelCount EXCEPT ![r] = @ + 1]
    /\ UNCHANGED <<phase, outcome, hasSlot, slotsUsed, slotRelCount>>

ReleaseSlot(r) ==
    /\ phase[r] = "Closing"
    /\ hasSlot[r]
    /\ held[r] = 0
    /\ slotRelCount[r] = 0
    /\ outcome[r] \in {"Done", "RejectedBudget", "Canceled", "FailedWrite"}
    /\ hasSlot' = [hasSlot EXCEPT ![r] = FALSE]
    /\ slotsUsed' = slotsUsed - 1
    /\ slotRelCount' = [slotRelCount EXCEPT ![r] = @ + 1]
    /\ phase' = [phase EXCEPT ![r] = outcome[r]]
    /\ UNCHANGED <<outcome, held, budgetUsed, budgetRelCount>>

Retry(r) ==
    /\ phase[r] \in TerminalPhases
    /\ ~hasSlot[r]
    /\ held[r] = 0
    /\ phase' = [phase EXCEPT ![r] = "Idle"]
    /\ outcome' = [outcome EXCEPT ![r] = "None"]
    /\ slotRelCount' = [slotRelCount EXCEPT ![r] = 0]
    /\ budgetRelCount' = [budgetRelCount EXCEPT ![r] = 0]
    /\ UNCHANGED <<hasSlot, held, slotsUsed, budgetUsed>>

Next ==
    \E r \in Reqs :
        \/ AcquireSlot(r)
        \/ RejectSlotBusy(r)
        \/ CancelWaiting(r)
        \/ ReserveUnit(r)
        \/ BudgetRejected(r)
        \/ StartStreaming(r)
        \/ BeginCloseDone(r)
        \/ BeginCloseCancel(r)
        \/ BeginCloseWriteFail(r)
        \/ ReleaseBudget(r)
        \/ ReleaseSlot(r)
        \/ Retry(r)

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in [Reqs -> Phases]
    /\ outcome \in [Reqs -> Outcomes]
    /\ hasSlot \in [Reqs -> BOOLEAN]
    /\ held \in [Reqs -> 0..MaxReqUnits]
    /\ slotsUsed \in 0..MaxSlots
    /\ budgetUsed \in 0..BudgetCap
    /\ slotRelCount \in [Reqs -> 0..2]
    /\ budgetRelCount \in [Reqs -> 0..2]

SlotBound ==
    /\ slotsUsed >= 0
    /\ slotsUsed <= MaxSlots
    /\ slotsUsed = ActiveSlots

BudgetBound ==
    /\ budgetUsed >= 0
    /\ budgetUsed <= BudgetCap
    /\ budgetUsed = SumHeld

BudgetRequiresSlot ==
    \A r \in Reqs : held[r] > 0 => hasSlot[r]

ActivePhaseHasSlot ==
    \A r \in Reqs : phase[r] \in ActivePhases => hasSlot[r]

IdleAndTerminalNoLeak ==
    \A r \in Reqs : phase[r] \in ({"Idle"} \cup TerminalPhases) => (~hasSlot[r] /\ held[r] = 0)

NoDoubleRelease ==
    \A r \in Reqs : slotRelCount[r] <= 1 /\ budgetRelCount[r] <= 1

TerminalReleaseAccounting ==
    \A r \in Reqs :
        /\ (phase[r] = "RejectedBusy" => (slotRelCount[r] = 0 /\ budgetRelCount[r] = 0))
        /\ (phase[r] \in {"Done", "RejectedBudget", "FailedWrite"} => slotRelCount[r] = 1)
        /\ (phase[r] = "FailedWrite" => budgetRelCount[r] = 1)

====
