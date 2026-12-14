---- MODULE InformerRuntimeOwnership ----
EXTENDS Naturals, FiniteSets

CONSTANTS OwnerUIDs, VMIs, IPs, MaxGen

VARIABLES
    vmPresent,
    vmDeleted,
    vmUID,
    vmGen,
    vmMaxGen,
    vmDesiredIP,
    vmiObserved,
    vmiPhase,
    vmiOwner,
    vmiGen,
    vmiIP,
    vmiTime,
    vmiSeq,
    everActiveVMI,
    podPhase,
    podOwner,
    podGen,
    podIP,
    podTime,
    podSeq,
    everActivePod,
    nextSeq,
    pendingFailures,
    emittedDegraded,
    emittedFatalVM,
    auditViolation

vars == <<
    vmPresent, vmDeleted, vmUID, vmGen, vmMaxGen, vmDesiredIP,
    vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
    podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod,
    nextSeq, pendingFailures, emittedDegraded, emittedFatalVM, auditViolation
>>

Gens == 1..MaxGen
GensWithZero == 0..MaxGen
OwnersWithUnknown == OwnerUIDs \cup {"unknown"}
OwnersWithNone == OwnerUIDs \cup {"none"}
IPsWithNone == IPs \cup {"none"}
SlotNames == {"n1", "n2"}
SlotName(v) == IF v = "v2" THEN "n2" ELSE "n1"
Phases == {"Absent", "Pending", "Running", "Failed", "Succeeded", "Deleted"}
UpsertPhases == {"Pending", "Running", "Failed", "Succeeded"}
VMIUpsertPhases == {"Pending", "Running", "Failed"}
PodUpsertPhases == {"Running", "Failed"}
LivePhases == {"Pending", "Running"}
TerminalPhases == {"Failed", "Succeeded"}
InactivePhases == {"Failed", "Succeeded", "Deleted"}
TimeBuckets == 1..2
MaxSeq == 4
AuditCodes == {
    "none",
    "false_degraded",
    "high_gen_masked",
    "silent_drop",
    "cold_historical_masked",
    "shared_name_order_masked",
    "shared_name_active_cold_emitted",
    "unknown_active_cold_masked"
}

FirstSeq(vS, pS, v) ==
    IF vS[v] > 0 /\ (pS[v] = 0 \/ vS[v] < pS[v]) THEN vS[v] ELSE pS[v]

UIDOnlyFirstSeqIn(vS, pS, v) ==
    IF vS[v] > 0 /\ (pS[v] = 0 \/ vS[v] < pS[v]) THEN vS[v] ELSE pS[v]

SlotUsed(x) ==
    vmiSeq[x] > 0 \/ podSeq[x] > 0

SlotRetired(x) ==
    /\ SlotUsed(x)
    /\ vmiPhase[x] \notin LivePhases
    /\ podPhase[x] \notin LivePhases

HasIP1Now ==
    vmDesiredIP = "ip1" \/ (\E x \in VMIs : vmiIP[x] = "ip1" \/ podIP[x] = "ip1")

HasIP2Now ==
    vmDesiredIP = "ip2" \/ (\E x \in VMIs : vmiIP[x] = "ip2" \/ podIP[x] = "ip2")

HighOrForeignNow ==
    \/ vmMaxGen = 3
    \/ vmUID = "u2"
    \/ (\E x \in VMIs :
            \/ vmiGen[x] = 3
            \/ podGen[x] = 3
            \/ vmiOwner[x] = "u2"
            \/ podOwner[x] = "u2"
            \/ (vmiObserved[x] /\ vmiOwner[x] = "unknown")
            \/ (podSeq[x] > 0 /\ podGen[x] = 0))

SingleSlotU1IP1Domain ==
    /\ vmPresent
    /\ ~vmDeleted
    /\ vmUID = "u1"
    /\ vmDesiredIP = "ip1"
    /\ ~HasIP2Now
    /\ ~SlotUsed("v2")
    /\ ~SlotUsed("v3")
    /\ vmiOwner["v1"] \in {"unknown", "u1"}
    /\ podOwner["v1"] \in {"unknown", "u1"}

TwoSlotU1IP1Domain ==
    /\ vmPresent
    /\ ~vmDeleted
    /\ vmUID = "u1"
    /\ vmDesiredIP = "ip1"
    /\ ~HasIP2Now
    /\ ~SlotUsed("v3")
    /\ vmiOwner["v1"] \in {"unknown", "u1"}
    /\ podOwner["v1"] \in {"unknown", "u1"}
    /\ vmiOwner["v2"] \in {"unknown", "u1"}
    /\ podOwner["v2"] \in {"unknown", "u1"}

CleanRetiredV1 ==
    /\ TwoSlotU1IP1Domain
    /\ ~emittedFatalVM
    /\ SlotRetired("v1")
    /\ vmiObserved["v1"]
    /\ everActiveVMI["v1"]
    /\ vmiOwner["v1"] = "u1"
    /\ (podSeq["v1"] > 0 =>
           /\ vmiPhase["v1"] = "Deleted"
           /\ podPhase["v1"] = "Deleted"
           /\ {vmiSeq["v1"], podSeq["v1"]} = {1, 2}
           /\ vmiTime["v1"] \in {1, 2}
           /\ vmiTime["v1"] <= podTime["v1"]
           /\ podGen["v1"] <= vmiGen["v1"])

ActiveU1IP1SlotDomain(v) ==
    \/ (v = "v1" /\ SingleSlotU1IP1Domain /\ ~emittedFatalVM)
    \/ (v = "v2" /\ CleanRetiredV1)

V1RetiredBothUsed ==
    /\ CleanRetiredV1
    /\ podSeq["v1"] > 0

CanSplitTime(v) ==
    /\ v \in {"v1", "v2"}
    /\ vmPresent
    /\ ~vmDeleted
    /\ vmUID = "u1"
    /\ vmDesiredIP = "ip1"
    /\ (\/ (vmGen \in {1, 2} /\ vmMaxGen \in {1, 2})
        \/ (vmGen = 3 /\ vmMaxGen = 3 /\ ActiveU1IP1SlotDomain(v)))
    /\ ~HasIP2Now
    /\ ~SlotUsed("v3")
    /\ (v = "v2" => vmiTime["v1"] <= 1)

TwoSlotSplitDomain ==
    /\ vmPresent
    /\ ~vmDeleted
    /\ vmUID = "u1"
    /\ vmDesiredIP = "ip1"
    /\ vmGen \in {1, 2}
    /\ vmMaxGen \in {1, 2}
    /\ ~HasIP2Now
    /\ ~SlotUsed("v3")
    /\ vmiOwner["v1"] \in {"unknown", "u1"}
    /\ podOwner["v1"] \in {"unknown", "u1"}
    /\ vmiGen["v1"] \in {0, 1, 2}
    /\ podGen["v1"] \in {0, 1, 2}
    /\ vmiGen["v2"] \in {0, 1, 2}
    /\ podGen["v2"] \in {0, 1, 2}

V1SplitActive ==
    /\ TwoSlotSplitDomain
    /\ vmiObserved["v1"]
    /\ podSeq["v1"] > 0
    /\ vmiTime["v1"] = 1
    /\ podTime["v1"] = 2

RuntimeTargetMatchesFor(u, g, wantIP, owner, gen, ip) ==
    /\ ~(u # "none" /\ owner # "unknown" /\ owner # u)
    /\ ~(u # "none" /\ owner = "unknown" /\ g > 0 /\ gen > g)
    /\ ~(g > 0 /\ gen > 0 /\ gen < g)
    /\ (wantIP # "none" => ip = wantIP)

VMIEntrySupersedesIn(
    u, g, wantIP,
    vPh, vOwn, vG, vI, vT, vS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
    cand
) ==
    /\ cand # fVMI
    /\ vPh[cand] \in LivePhases
    /\ ~(u # "none" /\ vOwn[cand] # "unknown" /\ vOwn[cand] # u)
    /\ LET diffOwners == vOwn[cand] # "unknown" /\ fOwner # "unknown" /\ vOwn[cand] # fOwner
           failFromOther == u # "none" /\ fOwner # "unknown" /\ fOwner # u
           confirmedSame == vOwn[cand] # "unknown" /\ fOwner # "unknown" /\ vOwn[cand] = fOwner /\ (u = "none" \/ vOwn[cand] = u)
           candUnverified == u # "none" /\ vOwn[cand] = "unknown"
           failMatchesRT == u = "none" \/ fOwner = "unknown" \/ fOwner = u
       IN
       IF failFromOther /\ vOwn[cand] = u THEN TRUE
       ELSE IF confirmedSame /\ vG[cand] > 0 /\ fGen > 0 /\ vG[cand] # fGen THEN vG[cand] > fGen
       ELSE IF confirmedSame /\ g > 0 /\ fGen >= g /\ vG[cand] < g THEN FALSE
       ELSE IF confirmedSame /\ g > 0 /\ vG[cand] >= g /\ fGen > 0 /\ fGen < g THEN TRUE
       ELSE IF confirmedSame /\ g > 0 /\ vG[cand] > 0 /\ vG[cand] < g /\ fGen = 0 THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ failMatchesRT /\ g > 0 /\ fGen >= g /\ vG[cand] < g THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ failMatchesRT /\ g > 0 /\ vG[cand] > 0 /\ vG[cand] < g /\ fGen = 0 THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ failMatchesRT /\ vG[cand] > 0 /\ fGen > 0 /\ vG[cand] < fGen /\ (g = 0 \/ fGen <= g) THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ candUnverified /\ g > 0 /\ vG[cand] > g THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ candUnverified /\ fOwner = u THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ vOwn[cand] = "unknown" /\ fOwner = "unknown" /\ vG[cand] > 0 /\ fGen > 0 /\ vG[cand] > fGen /\ (g = 0 \/ (vG[cand] <= g /\ fGen < g)) THEN TRUE
       ELSE IF diffOwners THEN (vT[cand] > 0 /\ fTime > 0 /\ vT[cand] > fTime)
       ELSE IF vT[cand] > 0 /\ fTime > 0 /\ vT[cand] # fTime THEN vT[cand] > fTime
       ELSE IF wantIP # "none" /\ vPh[cand] = "Running" /\ RuntimeTargetMatchesFor(u, g, wantIP, vOwn[cand], vG[cand], vI[cand]) /\ fIP # wantIP THEN TRUE
       ELSE IF wantIP # "none" /\ fIP = wantIP /\ ~(vPh[cand] = "Running" /\ RuntimeTargetMatchesFor(u, g, wantIP, vOwn[cand], vG[cand], vI[cand])) /\ ~fEverActive THEN FALSE
       ELSE IF fEverActive THEN vS[cand] > fSeq
       ELSE FALSE

PodSupersedesIn(
    u, g, wantIP,
    vPh,
    pPh, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
    cand, candOwner, candGen
) ==
    /\ cand # fVMI
    /\ pPh[cand] = "Running"
    /\ vPh[cand] \notin TerminalPhases
    /\ ~(u # "none" /\ candOwner # "unknown" /\ candOwner # u)
    /\ LET diffOwners == candOwner # "unknown" /\ fOwner # "unknown" /\ candOwner # fOwner
           failFromOther == u # "none" /\ fOwner # "unknown" /\ fOwner # u
           confirmedSame == candOwner # "unknown" /\ fOwner # "unknown" /\ candOwner = fOwner /\ (u = "none" \/ candOwner = u)
           candUnverified == u # "none" /\ candOwner = "unknown"
           failMatchesRT == u = "none" \/ fOwner = "unknown" \/ fOwner = u
           matchesTarget == RuntimeTargetMatchesFor(u, g, wantIP, candOwner, candGen, pI[cand])
       IN
       IF failFromOther /\ candOwner = u THEN matchesTarget
       ELSE IF confirmedSame /\ candGen > 0 /\ fGen > 0 /\ candGen # fGen THEN (candGen > fGen /\ matchesTarget)
       ELSE IF confirmedSame /\ g > 0 /\ fGen >= g /\ candGen < g THEN FALSE
       ELSE IF confirmedSame /\ g > 0 /\ candGen >= g /\ fGen > 0 /\ fGen < g THEN matchesTarget
       ELSE IF confirmedSame /\ g > 0 /\ candGen > 0 /\ candGen < g /\ fGen = 0 THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ failMatchesRT /\ g > 0 /\ fGen >= g /\ candGen < g THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ failMatchesRT /\ g > 0 /\ candGen > 0 /\ candGen < g /\ fGen = 0 THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ failMatchesRT /\ candGen > 0 /\ fGen > 0 /\ candGen < fGen /\ (g = 0 \/ fGen <= g) THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ candUnverified /\ g > 0 /\ candGen > g THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ candUnverified /\ fOwner = u THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ candOwner = "unknown" /\ fOwner = "unknown" /\ candGen > 0 /\ fGen > 0 /\ candGen > fGen /\ (g = 0 \/ (candGen <= g /\ fGen < g)) THEN matchesTarget
       ELSE IF diffOwners THEN (pT[cand] > 0 /\ fTime > 0 /\ pT[cand] > fTime /\ (wantIP = "none" \/ pI[cand] = wantIP))
       ELSE IF ~matchesTarget THEN FALSE
       ELSE IF pT[cand] > 0 /\ fTime > 0 /\ pT[cand] # fTime THEN pT[cand] > fTime
       ELSE IF wantIP # "none" /\ fIP # wantIP THEN TRUE
       ELSE IF fEverActive THEN pS[cand] > fSeq
       ELSE FALSE

UnobservedPodSupersededByRunningVMIIn(
    u, g, vObs, vPh, vOwn, vG, vT,
    fVMI, fOwner, fGen, refTime
) ==
    /\ ~vObs[fVMI]
    /\ \E cand \in VMIs \ {fVMI} :
           /\ vPh[cand] = "Running"
           /\ ~(u # "none" /\ vOwn[cand] # "unknown" /\ vOwn[cand] # u)
           /\ ~(vOwn[cand] # "unknown" /\ fOwner # "unknown" /\ vOwn[cand] # fOwner)
           /\ ~(u # "none" /\ vOwn[cand] = "unknown" /\ g > 0 /\ vG[cand] > g)
           /\ ~(u # "none" /\ vOwn[cand] = "unknown" /\ fOwner = u)
           /\ ~(g > 0 /\ fGen >= g /\ vG[cand] < g)
           /\ ~(g > 0 /\ vG[cand] > 0 /\ vG[cand] < g)
           /\ (vT[cand] = 0 \/ refTime = 0 \/ ~(refTime > vT[cand]))
           /\ ~(vG[cand] > 0 /\ fGen > 0 /\ fGen > vG[cand])

HasConfirmedCurrentGenVMI(u, g, vObs, vOwn, vG, eVMI, fVMI, fGen) ==
    /\ g > 0
    /\ fGen > 0
    /\ fGen < g
    /\ \E c \in VMIs \ {fVMI} :
           /\ vObs[c]
           /\ eVMI[c]
           /\ (u # "none" => vOwn[c] = u)
           /\ vG[c] >= g
           /\ vG[c] > fGen

FailureAttrsIn(v, vObs, vPh, vOwn, vG, vI, vT, vS, eVMI, pOwn, pG, pI, pT, pS, ePod) ==
    IF vPh[v] = "Failed"
    THEN [
        owner      |-> vOwn[v],
        gen        |-> vG[v],
        ip         |-> vI[v],
        time       |-> vT[v],
        seq        |-> FirstSeq(vS, pS, v),
        everActive |-> (eVMI[v] \/ ePod[v])
    ]
    ELSE [
        owner      |-> IF vObs[v] /\ vOwn[v] # "unknown" THEN vOwn[v] ELSE pOwn[v],
        gen        |-> IF pG[v] > 0 THEN pG[v] ELSE vG[v],
        ip         |-> IF pI[v] # "none" THEN pI[v] ELSE vI[v],
        time       |-> IF vObs[v] /\ vT[v] > 0 THEN vT[v] ELSE pT[v],
        seq        |-> FirstSeq(vS, pS, v),
        everActive |-> (ePod[v] \/ eVMI[v])
    ]

IsDeferredFailureSupersededIn(
    u, g, wantIP,
    vObs, vPh, vOwn, vG, vI, vT, vS,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive
) ==
    \/ (u # "none" /\ fOwner # "unknown" /\ fOwner # u)
    \/ (\E cand \in VMIs \ {fVMI} :
            VMIEntrySupersedesIn(
                u, g, wantIP,
                vPh, vOwn, vG, vI, vT, vS,
                fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                cand))
    \/ (\E cand \in VMIs \ {fVMI} :
            PodSupersedesIn(
                u, g, wantIP,
                vPh,
                pPh, pI, pT, pS,
                fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                cand, pOwn[cand], pG[cand]))

IsFailureImmediatelySupersededIn(
    u, g, wantIP,
    vObs, vPh, vOwn, vG, vI, vT, vS, eVMI,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive
) ==
    \/ IsDeferredFailureSupersededIn(
           u, g, wantIP,
           vObs, vPh, vOwn, vG, vI, vT, vS,
           pPh, pOwn, pG, pI, pT, pS,
           fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive)
    \/ (~fEverActive /\ HasConfirmedCurrentGenVMI(u, g, vObs, vOwn, vG, eVMI, fVMI, fGen))

CandidatePodDefersFailureIn(
    u, g, wantIP,
    vObs, vPh,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
    cand
) ==
    /\ u # "none"
    /\ fOwner = u
    /\ cand \in VMIs \ {fVMI}
    /\ pPh[cand] = "Running"
    /\ pOwn[cand] = "unknown"
    /\ ~vObs[cand]
    /\ ~(g > 0 /\ pG[cand] > g)
    /\ LET hypGen == IF pG[cand] = 0 THEN g ELSE pG[cand] IN
       PodSupersedesIn(
           u, g, wantIP,
           vPh,
           pPh, pI, pT, pS,
           fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
           cand, u, hypGen)

IsFailureDeferrableIn(
    u, g, wantIP,
    vObs, vPh,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive
) ==
    \E cand \in VMIs \ {fVMI} :
        CandidatePodDefersFailureIn(
            u, g, wantIP,
            vObs, vPh,
            pPh, pOwn, pG, pI, pT, pS,
            fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
            cand)

HasVerifiedSupersedingReplacement(
    u, g, wantIP,
    vObs, vPh, vOwn, vG, vI, vT, vS,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive
) ==
    \E cand \in VMIs \ {fVMI} :
        /\ vObs[cand]
        /\ vOwn[cand] = u
        /\ (\/ VMIEntrySupersedesIn(
                   u, g, wantIP,
                   vPh, vOwn, vG, vI, vT, vS,
                   fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                   cand)
            \/ PodSupersedesIn(
                   u, g, wantIP,
                   vPh,
                   pPh, pI, pT, pS,
                   fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                   cand, pOwn[cand], pG[cand]))

StepFalseDegraded(
    del, u, g, wantIP,
    vObs, vPh, vOwn, vG, vI, vT, vS,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive
) ==
    \/ (\E cand \in VMIs \ {fVMI} :
            /\ vPh[cand] = "Running"
            /\ u # "none"
            /\ vOwn[cand] = u
            /\ fOwner = u
            /\ vG[cand] >= g
            /\ vG[cand] >= fGen
            /\ RuntimeTargetMatchesFor(u, g, wantIP, vOwn[cand], vG[cand], vI[cand])
            /\ (vG[cand] > fGen
                \/ vT[cand] > fTime
                \/ (vT[cand] = fTime
                    /\ fEverActive
                    /\ vS[cand] > fSeq)))
    \/ (\E cand \in VMIs \ {fVMI} :
            LET cGen == IF pG[cand] > 0 THEN pG[cand] ELSE vG[cand] IN
            /\ pPh[cand] = "Running"
            /\ vPh[cand] \notin TerminalPhases
            /\ u # "none"
            /\ (pOwn[cand] = u \/ (vObs[cand] /\ vOwn[cand] = u))
            /\ fOwner = u
            /\ cGen >= g
            /\ cGen >= fGen
            /\ RuntimeTargetMatchesFor(u, g, wantIP, u, cGen, pI[cand])
            /\ (cGen > fGen
                \/ pT[cand] > fTime
                \/ (pT[cand] = fTime
                    /\ fEverActive
                    /\ pS[cand] > fSeq)))
    \/ (~del /\ \E cand \in VMIs \ {fVMI} :
            /\ u # "none"
            /\ fOwner = u
            /\ pPh[cand] = "Running"
            /\ pOwn[cand] = "unknown"
            /\ ~vObs[cand]
            /\ ~(g > 0 /\ pG[cand] > g)
            /\ LET hypGen == IF pG[cand] = 0 THEN g ELSE pG[cand] IN
               PodSupersedesIn(
                   u, g, wantIP,
                   vPh,
                   pPh, pI, pT, pS,
                   fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                   cand, u, hypGen))

StepHighGenMasked(
    u, g,
    vObs, vPh, vOwn, pPh, pOwn, pG,
    fVMI, fOwner, fGen, emittedNow
) ==
    /\ u # "none"
    /\ g > 0
    /\ fOwner = u
    /\ fGen >= g
    /\ (\A c \in VMIs \ {fVMI} :
            /\ ~(vPh[c] \in LivePhases /\ vOwn[c] = u)
            /\ ~(pPh[c] = "Running" /\ pOwn[c] = u)
            /\ ~(pPh[c] = "Running" /\ pOwn[c] = "unknown" /\ ~vObs[c] /\ pG[c] <= g))
    /\ ~emittedNow

StepColdHistoricalMasked(
    u, g, vPh, pPh,
    fVMI, fOwner, fGen, fEverActive, emittedNow
) ==
    /\ u # "none"
    /\ g > 0
    /\ fEverActive
    /\ (fOwner = u \/ fOwner = "unknown")
    /\ fGen > 0
    /\ fGen < g
    /\ (\A c \in VMIs \ {fVMI} : vPh[c] \notin LivePhases /\ pPh[c] # "Running")
    /\ ~emittedNow

StepSharedNameOrderMasked(
    u, g, wantIP,
    vObs, vPh, vOwn, vG, vI, vT, vS, eVMI,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fEverActive, emittedNow
) ==
    LET uidSeq == UIDOnlyFirstSeqIn(vS, pS, fVMI) IN
    /\ u # "none"
    /\ g > 0
    /\ fOwner = u
    /\ fGen >= g
    /\ (wantIP = "none" \/ fIP = wantIP)
    /\ \E w \in VMIs \ {fVMI} :
           /\ SlotName(w) = SlotName(fVMI)
           /\ pS[w] > 0
           /\ pS[w] < uidSeq
    /\ ~IsFailureImmediatelySupersededIn(
            u, g, wantIP,
            vObs, vPh, vOwn, vG, vI, vT, vS, eVMI,
            pPh, pOwn, pG, pI, pT, pS,
            fVMI, fOwner, fGen, fIP, fTime, uidSeq, fEverActive)
    /\ \A cand \in VMIs \ {fVMI} :
           ( /\ pPh[cand] = "Running"
             /\ pOwn[cand] = "unknown"
             /\ ~vObs[cand]
             /\ ~(g > 0 /\ pG[cand] > g) )
           => ( /\ (IF pG[cand] = 0 THEN g ELSE pG[cand]) <= fGen
                /\ ~(pT[cand] > 0 /\ fTime > 0 /\ pT[cand] > fTime)
                /\ pS[cand] <= uidSeq )
    /\ ~emittedNow

StepColdHistoricalFalseEmit(
    u, g, vObs, vOwn, vG, eVMI,
    fVMI, fGen, fEverActive, emitNow, deferNow
) ==
    /\ g > 0
    /\ fGen > 0
    /\ fGen < g
    /\ ~fEverActive
    /\ (\E c \in VMIs \ {fVMI} :
            /\ vObs[c]
            /\ eVMI[c]
            /\ (u # "none" => vOwn[c] = u)
            /\ vG[c] >= g
            /\ vG[c] > fGen)
    /\ (emitNow \/ deferNow)

StepUnknownActiveColdHistoricalMasked(
    u, g, vObs, vPh, vOwn, vG, eVMI, pPh,
    fVMI, fOwner, fGen, fEverActive, emittedNow
) ==
    /\ u # "none"
    /\ g > 0
    /\ ~fEverActive
    /\ (fOwner = u \/ fOwner = "unknown")
    /\ fGen > 0
    /\ fGen < g
    /\ ~(\E c \in VMIs \ {fVMI} :
            /\ vObs[c]
            /\ eVMI[c]
            /\ vOwn[c] = u
            /\ vG[c] >= g
            /\ vG[c] > fGen)
    /\ (\A c \in VMIs \ {fVMI} :
            /\ vPh[c] \notin LivePhases
            /\ pPh[c] # "Running")
    /\ ~emittedNow

StepSilentDrop(
    prevPending, nextPending, nextEmitted,
    del, u, g, wantIP,
    vObs, vPh, vOwn, vG, vI, vT, vS, eVMI,
    pPh, pOwn, pG, pI, pT, pS, ePod
) ==
    \E p \in prevPending :
        LET fa == FailureAttrsIn(p, vObs, vPh, vOwn, vG, vI, vT, vS, eVMI, pOwn, pG, pI, pT, pS, ePod) IN
        /\ p \notin nextPending
        /\ ~del
        /\ u # "none"
        /\ fa.owner = u
        /\ ~nextEmitted
        /\ ~HasVerifiedSupersedingReplacement(
                u, g, wantIP,
                vObs, vPh, vOwn, vG, vI, vT, vS,
                pPh, pOwn, pG, pI, pT, pS,
                p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)

Init ==
    /\ vmPresent = FALSE
    /\ vmDeleted = FALSE
    /\ vmUID = "none"
    /\ vmGen = 0
    /\ vmMaxGen = 0
    /\ vmDesiredIP = "none"
    /\ vmiObserved = [v \in VMIs |-> FALSE]
    /\ vmiPhase = [v \in VMIs |-> "Absent"]
    /\ vmiOwner = [v \in VMIs |-> "unknown"]
    /\ vmiGen = [v \in VMIs |-> 0]
    /\ vmiIP = [v \in VMIs |-> "none"]
    /\ vmiTime = [v \in VMIs |-> 0]
    /\ vmiSeq = [v \in VMIs |-> 0]
    /\ everActiveVMI = [v \in VMIs |-> FALSE]
    /\ podPhase = [v \in VMIs |-> "Absent"]
    /\ podOwner = [v \in VMIs |-> "unknown"]
    /\ podGen = [v \in VMIs |-> 0]
    /\ podIP = [v \in VMIs |-> "none"]
    /\ podTime = [v \in VMIs |-> 0]
    /\ podSeq = [v \in VMIs |-> 0]
    /\ everActivePod = [v \in VMIs |-> FALSE]
    /\ nextSeq = 0
    /\ pendingFailures = {}
    /\ emittedDegraded = FALSE
    /\ emittedFatalVM = FALSE
    /\ auditViolation = "none"

ThreeSlotPreV2Domain ==
    /\ vmPresent
    /\ ~vmDeleted
    /\ vmUID = "u1"
    /\ vmDesiredIP = "ip1"
    /\ vmGen = 2
    /\ vmMaxGen = 2
    /\ vmiTime["v1"] <= 1
    /\ \A x \in {"v1", "v2"} :
           /\ vmiIP[x] \in {"none", "ip1"}
           /\ podIP[x] \in {"none", "ip1"}
           /\ vmiGen[x] \in {0, 2}
           /\ podGen[x] \in {0, 2}
           /\ vmiOwner[x] \in {"unknown", "u1"}
           /\ podOwner[x] \in {"unknown", "u1"}

ThreeSlotCleanDomain ==
    /\ ThreeSlotPreV2Domain
    /\ podSeq["v1"] > 0
    /\ podPhase["v2"] = "Running"
    /\ podOwner["v2"] = "unknown"
    /\ ~vmiObserved["v2"]

ReplacementCleanDomain ==
    /\ vmPresent
    /\ ~vmDeleted
    /\ vmUID = "u1"
    /\ vmDesiredIP = "ip1"
    /\ vmGen \in {1, 2}
    /\ vmMaxGen \in {1, 2}
    /\ ~HasIP2Now
    /\ \A x \in VMIs :
           /\ vmiIP[x] \in {"none", "ip1"}
           /\ podIP[x] \in {"none", "ip1"}
           /\ vmiGen[x] \in {0, 1, 2}
           /\ podGen[x] \in {0, 1, 2}

ThreeSlotColdV3WitnessPre ==
    /\ ReplacementCleanDomain
    /\ vmGen = 2
    /\ podSeq["v3"] = 0
    /\ (~SlotUsed("v3") => (nextSeq = 0 \/ (nextSeq = 1 /\ SlotRetired("v1") /\ ~SlotUsed("v2"))))
    /\ \A x \in {"v1", "v2"} :
           /\ (vmiObserved[x] => vmiGen[x] = 1)
           /\ (podSeq[x] > 0 => podGen[x] = 1)
           /\ vmiOwner[x] \in {"unknown", "u1"}
           /\ podOwner[x] \in {"unknown", "u1"}
    /\ (vmiObserved["v3"] => vmiGen["v3"] = 2)

ThreeSlotColdV1WitnessPre ==
    /\ ReplacementCleanDomain
    /\ vmGen = 2
    /\ vmiObserved["v1"]
    /\ podSeq["v1"] = 0
    /\ vmiTime["v1"] = 1
    /\ everActiveVMI["v1"]
    /\ vmiOwner["v1"] = "u1"
    /\ vmiGen["v1"] = 2
    /\ SlotUsed("v2")
    /\ \A x \in {"v2", "v3"} :
           /\ vmiGen[x] \in {0, 1}
           /\ podGen[x] \in {0, 1}
           /\ ~everActiveVMI[x]
           /\ ~everActivePod[x]

VMUpsert(inUID, inGen, inDesiredIP, fatalStatus) ==
    /\ ~(vmPresent /\ ~vmDeleted /\ inUID = vmUID /\ inGen = vmGen /\ inDesiredIP = vmDesiredIP /\ ~fatalStatus)
    /\ (fatalStatus => (nextSeq = 0 /\ ~emittedFatalVM /\ ~SlotUsed("v3")))
    /\ (SlotUsed("v3") =>
           /\ inUID = "u1"
           /\ inGen <= 2
           /\ inDesiredIP = "ip1"
           /\ ~fatalStatus)
    /\ (vmUID = "none" => inUID = "u1")
    /\ (vmUID = "u2" => inUID = "u2")
    /\ (vmDeleted => inUID # vmUID)
    /\ (inUID = "u2" => (inGen = 2 /\ inDesiredIP = "ip1" /\ ~SlotUsed("v3")))
    /\ (inGen = 3 =>
           /\ inDesiredIP = "ip1"
           /\ (vmUID = "none" \/ (inUID = "u1" /\ (SingleSlotU1IP1Domain \/ CleanRetiredV1))))
    /\ inUID \in OwnerUIDs
    /\ inGen \in Gens
    /\ inDesiredIP \in IPs
    /\ fatalStatus \in BOOLEAN
    /\ LET isStaleCall == (vmPresent /\ ~vmDeleted /\ inUID = vmUID /\ inGen < vmGen) IN
       /\ (isStaleCall => ~fatalStatus)
       /\ (~isStaleCall =>
              /\ (vmPresent /\ ~vmDeleted /\ inUID = vmUID /\ inGen = vmGen => inDesiredIP = vmDesiredIP)
              /\ (HasIP2Now => inGen <= 2)
              /\ ((HighOrForeignNow \/ ~HasIP1Now \/ SlotUsed("v3")) => inDesiredIP = "ip1"))
    /\ LET sameUID == (vmUID = "none" \/ inUID = vmUID)
           skipOlder == (sameUID /\ vmGen > 0 /\ inGen < vmGen)
           nextUID == IF skipOlder THEN vmUID ELSE inUID
           nextGen == IF skipOlder THEN vmGen ELSE inGen
           nextMaxGen ==
               IF ~sameUID THEN inGen
               ELSE IF inGen > vmMaxGen THEN inGen
               ELSE vmMaxGen
           nextDesiredIP == IF skipOlder THEN vmDesiredIP ELSE inDesiredIP
           discardedSet == {p \in pendingFailures :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               \/ (nextUID # "none" /\ fa.owner # "unknown" /\ fa.owner # nextUID)
               \/ IsDeferredFailureSupersededIn(
                      nextUID, nextGen, nextDesiredIP,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      podPhase, podOwner, podGen, podIP, podTime, podSeq,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptSet == {p \in pendingFailures \ discardedSet :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               IsFailureDeferrableIn(
                   nextUID, nextGen, nextDesiredIP,
                   vmiObserved, vmiPhase,
                   podPhase, podOwner, podGen, podIP, podTime, podSeq,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedSet == pendingFailures \ (discardedSet \cup keptSet)
           nextEmitted == (emittedDegraded \/ (flushedSet # {}))
           silentDrop == StepSilentDrop(
               pendingFailures, keptSet, nextEmitted,
               FALSE, nextUID, nextGen, nextDesiredIP,
               vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
               podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod)
           falseDeg == \E p \in flushedSet :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               StepFalseDegraded(
                   FALSE, nextUID, nextGen, nextDesiredIP,
                   vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                   podPhase, podOwner, podGen, podIP, podTime, podSeq,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)
       IN
       /\ vmPresent' = TRUE
       /\ vmDeleted' = FALSE
       /\ vmUID' = nextUID
       /\ vmGen' = nextGen
       /\ vmMaxGen' = nextMaxGen
       /\ vmDesiredIP' = nextDesiredIP
       /\ pendingFailures' = keptSet
       /\ emittedDegraded' = nextEmitted
       /\ emittedFatalVM' = (emittedFatalVM \/ fatalStatus)
       /\ auditViolation' =
              IF auditViolation # "none" THEN auditViolation
              ELSE IF silentDrop THEN "silent_drop"
              ELSE IF falseDeg THEN "false_degraded"
              ELSE "none"
       /\ UNCHANGED <<
              vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
              podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod,
              nextSeq
          >>

VMDelete ==
    /\ vmPresent
    /\ ~vmDeleted
    /\ vmUID # "u2"
    /\ ~SlotUsed("v3")
    /\ (nextSeq <= 1 \/ pendingFailures # {})
    /\ vmPresent' = FALSE
    /\ vmDeleted' = TRUE
    /\ pendingFailures' = {}
    /\ UNCHANGED <<
           vmUID, vmGen, vmMaxGen, vmDesiredIP,
           vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
           podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod,
           nextSeq, emittedDegraded, emittedFatalVM, auditViolation
       >>

VMIUpsert(v, inOwner, inGen, inIP, inTime, inPhase) ==
    LET inPlaceGenBump ==
            /\ ActiveU1IP1SlotDomain(v)
            /\ vmiObserved[v]
            /\ vmiPhase[v] = "Running"
            /\ inPhase = "Running"
            /\ vmiOwner[v] = "u1"
            /\ inOwner = "u1"
            /\ inIP = vmiIP[v]
            /\ vmiTime[v] \in TimeBuckets
            /\ inTime = vmiTime[v]
            /\ vmiGen[v] > 0
            /\ inGen > vmiGen[v]
            /\ inGen <= vmGen
            /\ (podSeq[v] > 0 => podGen[v] <= vmiGen[v])
    IN
    /\ (inPhase # vmiPhase[v] \/ inPlaceGenBump)
    /\ vmiPhase[v] \notin InactivePhases
    /\ (vmiPhase[v] = "Running" => (inPhase = "Failed" \/ inPlaceGenBump))
    /\ (inPhase = "Running" => inIP \in IPs)
    /\ (inPhase = "Pending" =>
           /\ vmPresent
           /\ ~vmDeleted
           /\ vmUID = "u1"
           /\ (inGen <= 2 \/ ((CanSplitTime(v) \/ (vmGen = 3 /\ vmMaxGen = 3 /\ ActiveU1IP1SlotDomain(v))) /\ inGen = 3 /\ inOwner = "u1"))
           /\ (\A x \in VMIs \ {v} : vmiPhase[x] # "Pending")
           /\ (podSeq[v] = 0 =>
                  /\ inIP = "none"
                  /\ vmDesiredIP = "ip1"
                  /\ inOwner = "u1"
                  /\ (v = "v1" => nextSeq = 0)))
    /\ ((inPhase = "Failed" /\ ~vmiObserved[v]) => inIP \in IPs)
    /\ ((vmiPhase[v] = "Pending" /\ vmiIP[v] = "none" /\ podSeq[v] = 0 /\ inPhase = "Failed") => inIP = "none")
    /\ (v = "v2" => (SlotUsed("v1") \/ SlotUsed("v2") \/ SlotUsed("v3")))
    /\ ((v = "v2" /\ vmiObserved["v1"] /\ podGen["v1"] > 0 /\ podGen["v1"] < vmiGen["v1"]) => inTime >= vmiTime["v1"])
    /\ (vmiObserved[v] =>
           /\ (inGen = vmiGen[v] \/ inPlaceGenBump)
           /\ (vmiIP[v] # "none" => inIP = vmiIP[v])
           /\ inTime = vmiTime[v]
           /\ (vmiOwner[v] # "unknown" => inOwner = vmiOwner[v]))
    /\ (podSeq[v] > 0 =>
           /\ (inIP # "none" => inIP = podIP[v])
           /\ (~vmiObserved[v] => (inTime = podTime[v] \/ (inTime < podTime[v] /\ CanSplitTime(v))))
           /\ (podGen[v] > 0 =>
                  \/ inGen = podGen[v]
                  \/ (podGen[v] < inGen
                      /\ (\/ (vmiObserved[v] /\ (inGen = vmiGen[v] \/ inPlaceGenBump))
                          \/ (~vmiObserved[v]
                              /\ ActiveU1IP1SlotDomain(v)
                              /\ inOwner = "u1"
                              /\ inGen <= vmGen
                              /\ inPhase \in {"Running", "Failed"}))))
           /\ (podOwner[v] # "unknown" => inOwner = podOwner[v]))
    /\ LET threeSlotMode == (v = "v3" \/ SlotUsed("v3"))
           threeSlotOrderMode ==
               /\ threeSlotMode
               /\ (~SlotUsed("v3") => ThreeSlotCleanDomain)
               /\ SlotRetired("v1")
               /\ SlotUsed("v2")
               /\ everActivePod["v2"]
               /\ podGen["v2"] \in {0, 2}
               /\ vmiGen["v2"] \in {0, 2}
           threeSlotColdV3Mode ==
               /\ threeSlotMode
               /\ ThreeSlotColdV3WitnessPre
               /\ ~(SlotRetired("v1") /\ SlotUsed("v2") /\ everActivePod["v2"] /\ podGen["v2"] \in {0, 2} /\ vmiGen["v2"] \in {0, 2})
           threeSlotColdV1Mode ==
               /\ threeSlotMode
               /\ ThreeSlotColdV1WitnessPre
           maxThreeSeq == IF vmiSeq["v1"] > 0 /\ podSeq["v1"] > 0 THEN MaxSeq ELSE 3
           effOwnerCandidate == IF inOwner = "unknown" /\ vmiObserved[v] THEN vmiOwner[v] ELSE inOwner
       IN
       /\ (threeSlotMode => (threeSlotOrderMode \/ threeSlotColdV3Mode \/ threeSlotColdV1Mode))
       /\ (threeSlotOrderMode =>
              /\ vmPresent
              /\ ~vmDeleted
              /\ vmUID = "u1"
              /\ vmDesiredIP = "ip1"
              /\ (inIP # "none" => inIP = "ip1")
              /\ inGen = 2
              /\ (v = "v3" => inOwner = "u1"))
       /\ (threeSlotColdV3Mode =>
              /\ (inIP # "none" => inIP = "ip1")
              /\ (IF v = "v3"
                  THEN (inGen = 2 /\ (inTime = 1 \/ (inOwner = "u1" /\ inPhase \in LivePhases)))
                  ELSE (inPhase = "Failed" /\ inGen = 1 /\ inTime = 1 /\ inOwner \in {"unknown", "u1"})))
       /\ (threeSlotColdV1Mode =>
              /\ (inIP # "none" => inIP = "ip1")
              /\ (IF v = "v1"
                  THEN (inGen = 2 /\ inOwner = "u1")
                  ELSE (inPhase = "Failed" /\ inGen = 1 /\ inTime = 1 /\ inOwner \in {"unknown", "u1"})))
       /\ (vmiSeq[v] = 0 =>
              IF threeSlotOrderMode
              THEN (nextSeq < MaxSeq /\ (nextSeq < maxThreeSeq \/ podSeq[v] > 0))
              ELSE IF threeSlotColdV3Mode \/ threeSlotColdV1Mode
              THEN nextSeq < 3
              ELSE IF ((V1SplitActive /\ inGen = vmGen) \/ (V1RetiredBothUsed /\ inOwner = "u1" /\ inGen <= vmGen)) /\ v = "v2"
              THEN (nextSeq < 3 \/ (nextSeq = 3 /\ podSeq["v2"] > 0))
              ELSE (nextSeq < 2 \/ (nextSeq = 2 /\ v = "v2" /\ podSeq["v2"] > 0)))
       /\ (vmiIP[v] = "none" /\ podSeq[v] = 0 /\ inIP # "none" =>
              /\ (HasIP2Now => (effOwnerCandidate = "u1" /\ inGen <= 2))
              /\ ((HighOrForeignNow \/ ~HasIP1Now \/ threeSlotMode) => inIP = "ip1"))
    /\ (vmiSeq[v] = 0 /\ vmUID = "none" => nextSeq = 0)
    /\ (((inGen = 3 \/ inOwner # "u1") /\ inIP # "none") => inIP = "ip1")
    /\ ((vmUID = "none" /\ ~vmiObserved[v]) => (inIP \in {"ip1", "none"} /\ inTime = 1))
    /\ (inOwner = "unknown" => (inIP \in {"ip1", "none"} /\ (podSeq[v] = 0 => inTime = 1)))
    /\ inPhase \in VMIUpsertPhases
    /\ v \in VMIs
    /\ inOwner \in OwnersWithUnknown
    /\ inGen \in Gens
    /\ inIP \in IPsWithNone
    /\ inTime \in TimeBuckets
    /\ (inOwner = "u2" => (vmUID # "none" \/ (\E x \in VMIs : vmiOwner[x] = "u1" \/ podOwner[x] = "u1")))
    /\ (~vmiObserved[v] /\ podSeq[v] = 0 =>
           /\ (HasIP2Now => (inOwner = "u1" /\ inGen <= 2))
           /\ (inTime = 2 =>
                  \/ (v = "v3" /\ (\E x \in VMIs \ {v} : vmiTime[x] = 1 \/ podTime[x] = 1))
                  \/ (v = "v2" /\ ((vmiTime["v1"] = 1 /\ CanSplitTime("v2")) \/ (ActiveU1IP1SlotDomain("v2") /\ (vmiTime["v1"] = 2 \/ podTime["v1"] = 2))))
                  \/ (\A x \in VMIs \ {v} : vmiTime[x] # 2 /\ podTime[x] # 2)))
    /\ (~vmiObserved[v] /\ podSeq[v] > 0 /\ HasIP2Now => inOwner = "u1")
    /\ LET allocSeq == (vmiSeq[v] = 0)
           curSeq == IF allocSeq THEN nextSeq + 1 ELSE vmiSeq[v]
           nextNSeq == IF allocSeq THEN nextSeq + 1 ELSE nextSeq
           effOwner == IF inOwner = "unknown" /\ vmiObserved[v] THEN vmiOwner[v] ELSE inOwner
           effGen == IF inGen = 0 /\ vmiObserved[v] THEN vmiGen[v] ELSE inGen
           effIP == IF inIP = "none" /\ vmiObserved[v] THEN vmiIP[v] ELSE inIP
           effTime == IF inTime = 0 /\ vmiObserved[v] THEN vmiTime[v] ELSE inTime
           isFailed == (inPhase = "Failed")
           isTerminal == (inPhase \in TerminalPhases)
           wasEverActive == (everActiveVMI[v] \/ everActivePod[v] \/ podPhase[v] \in LivePhases)
           nextVObs == [vmiObserved EXCEPT ![v] = TRUE]
           nextVPh == [vmiPhase EXCEPT ![v] = inPhase]
           nextVOwn == [vmiOwner EXCEPT ![v] = effOwner]
           nextVG == [vmiGen EXCEPT ![v] = effGen]
           nextVI == [vmiIP EXCEPT ![v] = effIP]
           nextVT == [vmiTime EXCEPT ![v] = effTime]
           nextVS == [vmiSeq EXCEPT ![v] = curSeq]
           nextEVMI == [everActiveVMI EXCEPT ![v] = IF isTerminal THEN everActiveVMI[v] ELSE TRUE]
           nextPOwn == [podOwner EXCEPT ![v] =
               IF podPhase[v] \in LivePhases /\ podOwner[v] = "unknown" /\ effOwner # "unknown"
               THEN effOwner
               ELSE podOwner[v]]
           nextPG == [podGen EXCEPT ![v] =
               IF podPhase[v] \in LivePhases /\ podGen[v] = 0 /\ effGen > 0
               THEN effGen
               ELSE podGen[v]]
           fSeq == FirstSeq(nextVS, podSeq, v)
           immSup ==
               /\ isFailed
               /\ IsFailureImmediatelySupersededIn(
                      vmUID, vmGen, vmDesiredIP,
                      nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS, nextEVMI,
                      podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                      v, effOwner, effGen, effIP, effTime, fSeq, wasEverActive)
           deferThis ==
               /\ isFailed
               /\ ~immSup
               /\ ~vmDeleted
               /\ IsFailureDeferrableIn(
                      vmUID, vmGen, vmDesiredIP,
                      nextVObs, nextVPh,
                      podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                      v, effOwner, effGen, effIP, effTime, fSeq, wasEverActive)
           emitThis == (isFailed /\ ~immSup /\ ~deferThis)
           priorPending == pendingFailures \ {v}
           discardedPrior == {p \in priorPending :
               LET fa == FailureAttrsIn(p, nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS, nextEVMI, nextPOwn, nextPG, podIP, podTime, podSeq, everActivePod) IN
               \/ vmDeleted
               \/ (vmUID # "none" /\ fa.owner # "unknown" /\ fa.owner # vmUID)
               \/ IsDeferredFailureSupersededIn(
                      vmUID, vmGen, vmDesiredIP,
                      nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS,
                      podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptPrior == {p \in priorPending \ discardedPrior :
               LET fa == FailureAttrsIn(p, nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS, nextEVMI, nextPOwn, nextPG, podIP, podTime, podSeq, everActivePod) IN
               IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP,
                   nextVObs, nextVPh,
                   podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedPrior == priorPending \ (discardedPrior \cup keptPrior)
           nextPending == IF deferThis THEN keptPrior \cup {v} ELSE keptPrior
           nextEmitted == (emittedDegraded \/ emitThis \/ (flushedPrior # {}))
           falseDeg ==
               \/ (emitThis /\ StepFalseDegraded(
                      vmDeleted, vmUID, vmGen, vmDesiredIP,
                      nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS,
                      podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                      v, effOwner, effGen, effIP, effTime, fSeq, wasEverActive))
               \/ (\E p \in flushedPrior :
                      LET fa == FailureAttrsIn(p, nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS, nextEVMI, nextPOwn, nextPG, podIP, podTime, podSeq, everActivePod) IN
                      StepFalseDegraded(
                          vmDeleted, vmUID, vmGen, vmDesiredIP,
                          nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS,
                          podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                          p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive))
           highMasked ==
               /\ isFailed
               /\ StepHighGenMasked(
                      vmUID, vmGen,
                      nextVObs, nextVPh, nextVOwn, podPhase, nextPOwn, nextPG,
                      v, effOwner, effGen, emitThis)
           coldMasked ==
               /\ isFailed
               /\ StepColdHistoricalMasked(
                      vmUID, vmGen, nextVPh, podPhase,
                      v, effOwner, effGen, wasEverActive, emitThis)
           sharedOrderMasked ==
               /\ isFailed
               /\ StepSharedNameOrderMasked(
                      vmUID, vmGen, vmDesiredIP,
                      nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS, nextEVMI,
                      podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                      v, effOwner, effGen, effIP, effTime, wasEverActive, emitThis)
           sharedActiveColdEmitted ==
               /\ isFailed
               /\ StepColdHistoricalFalseEmit(
                      vmUID, vmGen, nextVObs, nextVOwn, nextVG, nextEVMI,
                      v, effGen, wasEverActive, emitThis, deferThis)
           unknownActiveColdMasked ==
               /\ isFailed
               /\ StepUnknownActiveColdHistoricalMasked(
                      vmUID, vmGen, nextVObs, nextVPh, nextVOwn, nextVG, nextEVMI, podPhase,
                      v, effOwner, effGen, wasEverActive, emitThis)
           silentDrop == StepSilentDrop(
               priorPending, keptPrior, nextEmitted,
               vmDeleted, vmUID, vmGen, vmDesiredIP,
               nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS, nextEVMI,
               podPhase, nextPOwn, nextPG, podIP, podTime, podSeq, everActivePod)
       IN
       /\ nextSeq' = nextNSeq
       /\ vmiObserved' = nextVObs
       /\ vmiPhase' = nextVPh
       /\ vmiOwner' = nextVOwn
       /\ vmiGen' = nextVG
       /\ vmiIP' = nextVI
       /\ vmiTime' = nextVT
       /\ vmiSeq' = nextVS
       /\ everActiveVMI' = nextEVMI
       /\ podOwner' = nextPOwn
       /\ podGen' = nextPG
       /\ pendingFailures' = nextPending
       /\ emittedDegraded' = nextEmitted
       /\ auditViolation' =
              IF auditViolation # "none" THEN auditViolation
              ELSE IF falseDeg THEN "false_degraded"
              ELSE IF highMasked THEN "high_gen_masked"
              ELSE IF coldMasked THEN "cold_historical_masked"
              ELSE IF sharedOrderMasked THEN "shared_name_order_masked"
              ELSE IF sharedActiveColdEmitted THEN "shared_name_active_cold_emitted"
              ELSE IF unknownActiveColdMasked THEN "unknown_active_cold_masked"
              ELSE IF silentDrop THEN "silent_drop"
              ELSE "none"
       /\ UNCHANGED <<
              vmPresent, vmDeleted, vmUID, vmGen, vmMaxGen, vmDesiredIP,
              podPhase, podIP, podTime, podSeq, everActivePod, emittedFatalVM
          >>

VMIDelete(v) ==
    /\ v \in VMIs
    /\ vmiPhase[v] \in LivePhases
    /\ (\/ nextSeq <= 1
        \/ pendingFailures # {}
        \/ (v = "v1" /\ nextSeq = 2 /\ vmiSeq["v1"] > 0 /\ podSeq["v1"] > 0 /\ (TwoSlotSplitDomain \/ CanSplitTime("v1")))
        \/ (v \in {"v1", "v2"} /\ nextSeq <= 3 /\ V1SplitActive)
        \/ (v \in {"v1", "v3"} /\ nextSeq <= 2 /\ ReplacementCleanDomain))
    /\ LET nextVPh == [vmiPhase EXCEPT ![v] = "Deleted"]
           discardedSet == {p \in pendingFailures :
               LET fa == FailureAttrsIn(p, vmiObserved, nextVPh, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               \/ vmDeleted
               \/ (vmUID # "none" /\ fa.owner # "unknown" /\ fa.owner # vmUID)
               \/ IsDeferredFailureSupersededIn(
                      vmUID, vmGen, vmDesiredIP,
                      vmiObserved, nextVPh, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      podPhase, podOwner, podGen, podIP, podTime, podSeq,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptSet == {p \in pendingFailures \ discardedSet :
               LET fa == FailureAttrsIn(p, vmiObserved, nextVPh, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP,
                   vmiObserved, nextVPh,
                   podPhase, podOwner, podGen, podIP, podTime, podSeq,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedSet == pendingFailures \ (discardedSet \cup keptSet)
           nextEmitted == (emittedDegraded \/ (flushedSet # {}))
           silentDrop == StepSilentDrop(
               pendingFailures, keptSet, nextEmitted,
               vmDeleted, vmUID, vmGen, vmDesiredIP,
               vmiObserved, nextVPh, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
               podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod)
       IN
       /\ vmiPhase' = nextVPh
       /\ pendingFailures' = keptSet
       /\ emittedDegraded' = nextEmitted
       /\ auditViolation' =
              IF auditViolation # "none" THEN auditViolation
              ELSE IF silentDrop THEN "silent_drop"
              ELSE "none"
       /\ UNCHANGED <<
              vmPresent, vmDeleted, vmUID, vmGen, vmMaxGen, vmDesiredIP,
              vmiObserved, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
              podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod,
              nextSeq, emittedFatalVM
          >>

LauncherPodUpsert(v, inOwner, inGen, inIP, inTime, inPhase) ==
    /\ inPhase # podPhase[v]
    /\ podPhase[v] \notin InactivePhases
    /\ (v = "v2" => (SlotUsed("v1") \/ SlotUsed("v2") \/ SlotUsed("v3")))
    /\ ((v = "v2" /\ vmiObserved["v1"] /\ podGen["v1"] > 0 /\ podGen["v1"] < vmiGen["v1"]) => inTime >= vmiTime["v1"])
    /\ (podSeq[v] > 0 =>
           /\ inIP = podIP[v]
           /\ inTime = podTime[v]
           /\ (podGen[v] > 0 => inGen = podGen[v]))
    /\ (vmiObserved[v] =>
           /\ (vmiIP[v] # "none" => inIP = vmiIP[v])
           /\ (podSeq[v] = 0 => (inTime = vmiTime[v] \/ (vmiTime[v] < inTime /\ CanSplitTime(v))))
           /\ (inGen > 0 =>
                  \/ inGen = vmiGen[v]
                  \/ (inGen < vmiGen[v]
                      /\ v \in {"v1", "v2"}
                      /\ vmiOwner[v] = "u1"
                      /\ (podSeq[v] > 0
                          \/ (ActiveU1IP1SlotDomain(v)
                              /\ vmiGen[v] <= vmGen
                              /\ vmiPhase[v] \in {"Running", "Failed"})))))
    /\ (~vmiObserved[v] => inOwner = "unknown")
    /\ (vmiObserved[v] => inOwner \in {"unknown", vmiOwner[v]})
    /\ LET preThreeSlotV2 ==
               /\ v = "v2"
               /\ ~SlotUsed("v2")
               /\ ~SlotUsed("v3")
               /\ SlotRetired("v1")
               /\ vmiSeq["v1"] > 0
               /\ podSeq["v1"] > 0
               /\ ThreeSlotPreV2Domain
           threeSlotMode == (v = "v3" \/ SlotUsed("v3"))
           threeSlotOrderMode ==
               /\ threeSlotMode
               /\ (~SlotUsed("v3") => ThreeSlotCleanDomain)
               /\ SlotRetired("v1")
               /\ SlotUsed("v2")
               /\ everActivePod["v2"]
               /\ podGen["v2"] \in {0, 2}
               /\ vmiGen["v2"] \in {0, 2}
           threeSlotColdV3Mode ==
               /\ threeSlotMode
               /\ SlotUsed("v3")
               /\ ThreeSlotColdV3WitnessPre
               /\ ~(SlotRetired("v1") /\ SlotUsed("v2") /\ everActivePod["v2"] /\ podGen["v2"] \in {0, 2} /\ vmiGen["v2"] \in {0, 2})
           threeSlotColdV1Mode ==
               /\ threeSlotMode
               /\ ThreeSlotColdV1WitnessPre
           maxThreeSeq == IF vmiSeq["v1"] > 0 /\ podSeq["v1"] > 0 THEN MaxSeq ELSE 3
       IN
       /\ (threeSlotMode => (threeSlotOrderMode \/ threeSlotColdV3Mode \/ threeSlotColdV1Mode))
       /\ (threeSlotOrderMode =>
              /\ vmPresent
              /\ ~vmDeleted
              /\ vmUID = "u1"
              /\ vmDesiredIP = "ip1"
              /\ inIP = "ip1"
              /\ inGen \in {0, 2})
       /\ (threeSlotColdV3Mode =>
              /\ v \in {"v1", "v2"}
              /\ inIP = "ip1"
              /\ inPhase = "Failed"
              /\ inGen = 1
              /\ inTime = 1)
       /\ (threeSlotColdV1Mode =>
              /\ inIP = "ip1"
              /\ (IF v = "v1"
                  THEN inGen \in {0, 2}
                  ELSE (inPhase = "Failed" /\ inGen = 1 /\ inTime = 1)))
       /\ (podSeq[v] = 0 =>
              IF threeSlotOrderMode
              THEN nextSeq < maxThreeSeq
              ELSE IF threeSlotColdV3Mode \/ threeSlotColdV1Mode
              THEN nextSeq < 3
              ELSE IF ((V1SplitActive /\ inGen \in {0, vmGen}) \/ (V1RetiredBothUsed /\ inGen <= vmGen)) /\ v = "v2"
              THEN (nextSeq < 3 \/ (nextSeq = 3 /\ vmiObserved["v2"]))
              ELSE IF preThreeSlotV2
              THEN nextSeq < 3
              ELSE (nextSeq < 2 \/ (nextSeq = 2 /\ v = "v2" /\ vmiObserved["v2"] /\ vmiOwner["v2"] = "u1" /\ CleanRetiredV1)))
    /\ (podSeq[v] = 0 /\ vmUID = "none" => nextSeq = 0)
    /\ (vmiPhase[v] \in InactivePhases /\ podPhase[v] = "Absent" => inPhase \in TerminalPhases)
    /\ ((inGen = 3 \/ inGen = 0) => inIP = "ip1")
    /\ (((inGen = 0 /\ ~vmiObserved[v] /\ ~(v = "v2" /\ vmPresent /\ ~vmDeleted /\ vmUID = "u1" /\ vmDesiredIP = "ip1" /\ vmGen = 2)) \/ (vmUID = "none" /\ podSeq[v] = 0)) => (inIP = "ip1" /\ inTime = 1))
    /\ inPhase \in PodUpsertPhases
    /\ v \in VMIs
    /\ inGen \in GensWithZero
    /\ inIP \in IPs
    /\ inTime \in TimeBuckets
    /\ (podSeq[v] = 0 /\ HasIP2Now => (inGen >= 1 /\ inGen <= 2))
    /\ (podSeq[v] = 0 /\ ~vmiObserved[v] =>
           /\ ((HighOrForeignNow \/ ~HasIP1Now) => inIP = "ip1")
           /\ (inTime = 2 =>
                  \/ (v = "v3" /\ (\E x \in VMIs \ {v} : vmiTime[x] = 1 \/ podTime[x] = 1))
                  \/ (v = "v2" /\ ((vmiTime["v1"] = 1 /\ CanSplitTime("v2")) \/ (ActiveU1IP1SlotDomain("v2") /\ (vmiTime["v1"] = 2 \/ podTime["v1"] = 2))))
                  \/ (\A x \in VMIs \ {v} : vmiTime[x] # 2 /\ podTime[x] # 2)))
    /\ LET allocSeq == (podSeq[v] = 0)
           curSeq == IF allocSeq THEN nextSeq + 1 ELSE podSeq[v]
           nextNSeq == IF allocSeq THEN nextSeq + 1 ELSE nextSeq
           effOwner == IF vmiObserved[v] /\ inOwner = "unknown" THEN vmiOwner[v] ELSE inOwner
           effGen == IF inGen = 0 /\ vmiObserved[v] THEN vmiGen[v] ELSE inGen
           isFailed == (inPhase = "Failed")
           isTerminal == (inPhase \in TerminalPhases)
           wasEverActive == (everActivePod[v] \/ everActiveVMI[v])
           nextPPh == [podPhase EXCEPT ![v] = inPhase]
           nextPOwn == [podOwner EXCEPT ![v] = effOwner]
           nextPG == [podGen EXCEPT ![v] = effGen]
           nextPI == [podIP EXCEPT ![v] = inIP]
           nextPT == [podTime EXCEPT ![v] = inTime]
           nextPS == [podSeq EXCEPT ![v] = curSeq]
           nextEPod == [everActivePod EXCEPT ![v] = IF isTerminal THEN everActivePod[v] ELSE TRUE]
           nextEVMI == [everActiveVMI EXCEPT ![v] = IF isTerminal THEN everActiveVMI[v] ELSE TRUE]
           fSeq == FirstSeq(vmiSeq, nextPS, v)
           refTime == IF vmiObserved[v] /\ vmiTime[v] > 0 THEN vmiTime[v] ELSE inTime
           immSup ==
               /\ isFailed
               /\ (\/ IsFailureImmediatelySupersededIn(
                          vmUID, vmGen, vmDesiredIP,
                          vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, nextEVMI,
                          nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                          v, effOwner, effGen, inIP, refTime, fSeq, wasEverActive)
                   \/ UnobservedPodSupersededByRunningVMIIn(
                          vmUID, vmGen, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiTime,
                          v, effOwner, effGen, refTime))
           deferThis ==
               /\ isFailed
               /\ ~immSup
               /\ ~vmDeleted
               /\ IsFailureDeferrableIn(
                      vmUID, vmGen, vmDesiredIP,
                      vmiObserved, vmiPhase,
                      nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                      v, effOwner, effGen, inIP, refTime, fSeq, wasEverActive)
           emitThis == (isFailed /\ ~immSup /\ ~deferThis)
           priorPending == IF isFailed THEN pendingFailures \ {v} ELSE pendingFailures
           discardedPrior == {p \in priorPending :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, nextEVMI, nextPOwn, nextPG, nextPI, nextPT, nextPS, nextEPod) IN
               \/ vmDeleted
               \/ (vmUID # "none" /\ fa.owner # "unknown" /\ fa.owner # vmUID)
               \/ IsDeferredFailureSupersededIn(
                      vmUID, vmGen, vmDesiredIP,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptPrior == {p \in priorPending \ discardedPrior :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, nextEVMI, nextPOwn, nextPG, nextPI, nextPT, nextPS, nextEPod) IN
               IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP,
                   vmiObserved, vmiPhase,
                   nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedPrior == priorPending \ (discardedPrior \cup keptPrior)
           nextPending == IF deferThis THEN keptPrior \cup {v} ELSE keptPrior
           nextEmitted == (emittedDegraded \/ emitThis \/ (flushedPrior # {}))
           falseDeg ==
               \/ (emitThis /\ StepFalseDegraded(
                      vmDeleted, vmUID, vmGen, vmDesiredIP,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                      v, effOwner, effGen, inIP, refTime, fSeq, wasEverActive))
               \/ (\E p \in flushedPrior :
                      LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, nextEVMI, nextPOwn, nextPG, nextPI, nextPT, nextPS, nextEPod) IN
                      StepFalseDegraded(
                          vmDeleted, vmUID, vmGen, vmDesiredIP,
                          vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                          nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                          p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive))
           highMasked ==
               /\ isFailed
               /\ StepHighGenMasked(
                      vmUID, vmGen,
                      vmiObserved, vmiPhase, vmiOwner, nextPPh, nextPOwn, nextPG,
                      v, effOwner, effGen, emitThis)
           coldMasked ==
               /\ isFailed
               /\ StepColdHistoricalMasked(
                      vmUID, vmGen, vmiPhase, nextPPh,
                      v, effOwner, effGen, wasEverActive, emitThis)
           sharedOrderMasked ==
               /\ isFailed
               /\ StepSharedNameOrderMasked(
                      vmUID, vmGen, vmDesiredIP,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, nextEVMI,
                      nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                      v, effOwner, effGen, inIP, refTime, wasEverActive, emitThis)
           sharedActiveColdEmitted ==
               /\ isFailed
               /\ StepColdHistoricalFalseEmit(
                      vmUID, vmGen, vmiObserved, vmiOwner, vmiGen, nextEVMI,
                      v, effGen, wasEverActive, emitThis, deferThis)
           unknownActiveColdMasked ==
               /\ isFailed
               /\ StepUnknownActiveColdHistoricalMasked(
                      vmUID, vmGen, vmiObserved, vmiPhase, vmiOwner, vmiGen, nextEVMI, nextPPh,
                      v, effOwner, effGen, wasEverActive, emitThis)
           silentDrop == StepSilentDrop(
               priorPending, keptPrior, nextEmitted,
               vmDeleted, vmUID, vmGen, vmDesiredIP,
               vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, nextEVMI,
               nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS, nextEPod)
       IN
       /\ nextSeq' = nextNSeq
       /\ podPhase' = nextPPh
       /\ podOwner' = nextPOwn
       /\ podGen' = nextPG
       /\ podIP' = nextPI
       /\ podTime' = nextPT
       /\ podSeq' = nextPS
       /\ everActivePod' = nextEPod
       /\ everActiveVMI' = nextEVMI
       /\ pendingFailures' = nextPending
       /\ emittedDegraded' = nextEmitted
       /\ auditViolation' =
              IF auditViolation # "none" THEN auditViolation
              ELSE IF falseDeg THEN "false_degraded"
              ELSE IF highMasked THEN "high_gen_masked"
              ELSE IF coldMasked THEN "cold_historical_masked"
              ELSE IF sharedOrderMasked THEN "shared_name_order_masked"
              ELSE IF sharedActiveColdEmitted THEN "shared_name_active_cold_emitted"
              ELSE IF unknownActiveColdMasked THEN "unknown_active_cold_masked"
              ELSE IF silentDrop THEN "silent_drop"
              ELSE "none"
       /\ UNCHANGED <<
              vmPresent, vmDeleted, vmUID, vmGen, vmMaxGen, vmDesiredIP,
              vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, emittedFatalVM
          >>

LauncherPodDelete(v) ==
    /\ v \in VMIs
    /\ podPhase[v] \in LivePhases
    /\ (\/ nextSeq <= 1
        \/ pendingFailures # {}
        \/ (v = "v1" /\ nextSeq = 2 /\ vmiSeq["v1"] > 0 /\ podSeq["v1"] > 0 /\ (TwoSlotSplitDomain \/ CanSplitTime("v1")))
        \/ (v \in {"v1", "v2"} /\ nextSeq <= 3 /\ V1SplitActive)
        \/ (v \in {"v1", "v3"} /\ nextSeq <= 2 /\ ReplacementCleanDomain))
    /\ LET nextPPh == [podPhase EXCEPT ![v] = "Deleted"]
           discardedSet == {p \in pendingFailures :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               \/ vmDeleted
               \/ (vmUID # "none" /\ fa.owner # "unknown" /\ fa.owner # vmUID)
               \/ IsDeferredFailureSupersededIn(
                      vmUID, vmGen, vmDesiredIP,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      nextPPh, podOwner, podGen, podIP, podTime, podSeq,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptSet == {p \in pendingFailures \ discardedSet :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP,
                   vmiObserved, vmiPhase,
                   nextPPh, podOwner, podGen, podIP, podTime, podSeq,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedSet == pendingFailures \ (discardedSet \cup keptSet)
           nextEmitted == (emittedDegraded \/ (flushedSet # {}))
           silentDrop == StepSilentDrop(
               pendingFailures, keptSet, nextEmitted,
               vmDeleted, vmUID, vmGen, vmDesiredIP,
               vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
               nextPPh, podOwner, podGen, podIP, podTime, podSeq, everActivePod)
       IN
       /\ podPhase' = nextPPh
       /\ pendingFailures' = keptSet
       /\ emittedDegraded' = nextEmitted
       /\ auditViolation' =
              IF auditViolation # "none" THEN auditViolation
              ELSE IF silentDrop THEN "silent_drop"
              ELSE "none"
       /\ UNCHANGED <<
              vmPresent, vmDeleted, vmUID, vmGen, vmMaxGen, vmDesiredIP,
              vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
              podOwner, podGen, podIP, podTime, podSeq, everActivePod,
              nextSeq, emittedFatalVM
          >>

TerminalStutter ==
    /\ UNCHANGED vars

Next ==
    \/ \E u \in OwnerUIDs, g \in Gens, ip \in IPs, fatal \in BOOLEAN :
           VMUpsert(u, g, ip, fatal)
    \/ VMDelete
    \/ \E v \in VMIs, own \in OwnersWithUnknown, g \in Gens, ip \in IPsWithNone, t \in TimeBuckets, ph \in VMIUpsertPhases :
           VMIUpsert(v, own, g, ip, t, ph)
    \/ \E v \in VMIs :
           VMIDelete(v)
    \/ \E v \in VMIs, own \in {"unknown"}, g \in GensWithZero, ip \in IPs, t \in TimeBuckets, ph \in PodUpsertPhases :
           LauncherPodUpsert(v, own, g, ip, t, ph)
    \/ \E v \in VMIs :
           LauncherPodDelete(v)
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ vmPresent \in BOOLEAN
    /\ vmDeleted \in BOOLEAN
    /\ vmUID \in OwnersWithNone
    /\ vmGen \in GensWithZero
    /\ vmMaxGen \in GensWithZero
    /\ vmDesiredIP \in IPsWithNone
    /\ vmiObserved \in [VMIs -> BOOLEAN]
    /\ vmiPhase \in [VMIs -> Phases]
    /\ vmiOwner \in [VMIs -> OwnersWithUnknown]
    /\ vmiGen \in [VMIs -> GensWithZero]
    /\ vmiIP \in [VMIs -> IPsWithNone]
    /\ vmiTime \in [VMIs -> 0..2]
    /\ vmiSeq \in [VMIs -> 0..MaxSeq]
    /\ everActiveVMI \in [VMIs -> BOOLEAN]
    /\ podPhase \in [VMIs -> Phases]
    /\ podOwner \in [VMIs -> OwnersWithUnknown]
    /\ podGen \in [VMIs -> GensWithZero]
    /\ podIP \in [VMIs -> IPsWithNone]
    /\ podTime \in [VMIs -> 0..2]
    /\ podSeq \in [VMIs -> 0..MaxSeq]
    /\ everActivePod \in [VMIs -> BOOLEAN]
    /\ nextSeq \in 0..MaxSeq
    /\ pendingFailures \in SUBSET VMIs
    /\ emittedDegraded \in BOOLEAN
    /\ emittedFatalVM \in BOOLEAN
    /\ auditViolation \in AuditCodes
    /\ \A v \in VMIs : (vmiObserved[v] /\ podSeq[v] > 0) => vmiTime[v] <= podTime[v]

PendingFailuresWellFormed ==
    /\ (vmDeleted => pendingFailures = {})
    /\ \A v \in pendingFailures :
           LET fa == FailureAttrsIn(v, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
           /\ vmUID # "none"
           /\ fa.owner = vmUID
           /\ ~IsDeferredFailureSupersededIn(
                   vmUID, vmGen, vmDesiredIP,
                   vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                   podPhase, podOwner, podGen, podIP, podTime, podSeq,
                   v, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)
           /\ IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP,
                   vmiObserved, vmiPhase,
                   podPhase, podOwner, podGen, podIP, podTime, podSeq,
                   v, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)

NoFalseDegradedOnConfirmedOrCandidateReplacement ==
    auditViolation # "false_degraded"

NoUnverifiedHighGenMasksCurrentVMFailure ==
    /\ auditViolation # "high_gen_masked"
    /\ \A v \in pendingFailures :
           \E cand \in VMIs \ {v} :
               /\ podPhase[cand] = "Running"
               /\ podOwner[cand] = "unknown"
               /\ ~vmiObserved[cand]
               /\ ~(vmGen > 0 /\ podGen[cand] > vmGen)

NoSilentDropOfDisprovedDeferredFailure ==
    auditViolation # "silent_drop"

NoColdHistoricalSuppressionAfterActiveLauncher ==
    /\ auditViolation # "cold_historical_masked"
    /\ \A v \in VMIs : everActivePod[v] => everActiveVMI[v]

StaleVMCallbackNeverDowngradesGeneration ==
    vmPresent => vmGen = vmMaxGen

UIDOrderIsolatedFromSharedNameHistory ==
    /\ auditViolation # "shared_name_order_masked"
    /\ \A v \in pendingFailures :
           LET uidSeq == UIDOnlyFirstSeqIn(vmiSeq, podSeq, v)
               fa == FailureAttrsIn(v, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod)
           IN
           /\ fa.seq = uidSeq
           /\ \E cand \in VMIs \ {v} :
                  LET hypGen == IF podGen[cand] = 0 THEN vmGen ELSE podGen[cand] IN
                  /\ podPhase[cand] = "Running"
                  /\ podOwner[cand] = "unknown"
                  /\ ~vmiObserved[cand]
                  /\ ~(vmGen > 0 /\ podGen[cand] > vmGen)
                  /\ (vmDesiredIP # "none" => podIP[cand] = vmDesiredIP)
                  /\ (\/ (hypGen > 0 /\ fa.gen > 0 /\ hypGen > fa.gen)
                      \/ (podTime[cand] > 0 /\ fa.time > 0 /\ podTime[cand] > fa.time)
                      \/ (vmDesiredIP # "none" /\ fa.ip # vmDesiredIP)
                      \/ ((everActiveVMI[v] \/ everActivePod[v]) /\ podSeq[cand] > uidSeq /\ ~(podTime[cand] > 0 /\ fa.time > 0 /\ podTime[cand] < fa.time)))
           /\ ~( /\ vmUID # "none"
                 /\ fa.owner = vmUID
                 /\ \E w \in VMIs \ {v} :
                        /\ SlotName(w) = SlotName(v)
                        /\ podSeq[w] > 0
                        /\ podSeq[w] < uidSeq
                 /\ \A cand \in VMIs \ {v} :
                        ( /\ podPhase[cand] = "Running"
                          /\ podOwner[cand] = "unknown"
                          /\ ~vmiObserved[cand]
                          /\ ~(vmGen > 0 /\ podGen[cand] > vmGen) )
                        => ( /\ (IF podGen[cand] = 0 THEN vmGen ELSE podGen[cand]) <= fa.gen
                             /\ ~(podTime[cand] > 0 /\ fa.time > 0 /\ podTime[cand] > fa.time)
                             /\ ~(vmDesiredIP # "none" /\ fa.ip # vmDesiredIP /\ podIP[cand] = vmDesiredIP)
                             /\ podSeq[cand] <= uidSeq ) )

ColdHistoricalSuppressionIsolatedByUID ==
    auditViolation # "shared_name_active_cold_emitted"

UnknownActiveUIDNeverSuppressesColdFailure ==
    auditViolation # "unknown_active_cold_masked"

====
