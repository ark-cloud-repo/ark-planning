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
    activeVMI,
    staleActiveVMIs,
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
    activeVMI, staleActiveVMIs,
    vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
    podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod,
    nextSeq, pendingFailures, emittedDegraded, emittedFatalVM, auditViolation
>>

Gens == 1..MaxGen
GensWithZero == 0..MaxGen
OwnersWithUnknown == OwnerUIDs \cup {"unknown"}
OwnersWithNone == OwnerUIDs \cup {"none"}
VMIsWithNone == VMIs \cup {"none"}
IPsWithNone == IPs \cup {"none"}
Phases == {"Absent", "Pending", "Running", "Failed", "Succeeded", "Deleted"}
UpsertPhases == {"Pending", "Running", "Failed", "Succeeded"}
LivePhases == {"Pending", "Running"}
TerminalPhases == {"Failed", "Succeeded"}
InactivePhases == {"Failed", "Succeeded", "Deleted"}
TimeBuckets == 1..2
MaxSeq == 4
AuditCodes == {"none", "false_degraded", "high_gen_masked", "silent_drop", "cold_historical_masked"}

FirstSeq(vS, pS, v) ==
    IF vS[v] > 0 /\ (pS[v] = 0 \/ vS[v] < pS[v]) THEN vS[v] ELSE pS[v]

RuntimeTargetMatchesFor(u, g, wantIP, owner, gen, ip) ==
    /\ ~(u # "none" /\ owner # "unknown" /\ owner # u)
    /\ ~(u # "none" /\ owner = "unknown" /\ g > 0 /\ gen > g)
    /\ ~(g > 0 /\ gen > 0 /\ gen < g)
    /\ (wantIP # "none" => ip = wantIP)

IsActiveVMITrustworthyIn(u, g, wantIP, act, staleSet, vObs, vPh, vOwn, vG, vI, pPh, pOwn, pG, pI) ==
    /\ act \in VMIs
    /\ act \notin staleSet
    /\ (\/ (vPh[act] \in LivePhases /\ RuntimeTargetMatchesFor(u, g, wantIP, vOwn[act], vG[act], vI[act]))
        \/ (vObs[act] /\ vPh[act] \notin InactivePhases /\ RuntimeTargetMatchesFor(u, g, wantIP, vOwn[act], vG[act], vI[act]))
        \/ (pPh[act] = "Running" /\ vPh[act] \notin TerminalPhases /\ RuntimeTargetMatchesFor(u, g, wantIP, pOwn[act], pG[act], pI[act])))

VMIEntrySupersedesIn(
    u, g, wantIP, act, staleSet,
    vObs, vPh, vOwn, vG, vI, vT, vS,
    pPh, pOwn, pG, pI,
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
           activeTrust == IsActiveVMITrustworthyIn(u, g, wantIP, act, staleSet, vObs, vPh, vOwn, vG, vI, pPh, pOwn, pG, pI)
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
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ candUnverified /\ fOwner = u /\ ~(activeTrust /\ act = cand /\ fVMI # act) THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ vOwn[cand] = "unknown" /\ fOwner = "unknown" /\ vG[cand] > 0 /\ fGen > 0 /\ vG[cand] > fGen /\ (g = 0 \/ (vG[cand] <= g /\ fGen < g)) THEN TRUE
       ELSE IF diffOwners THEN (vT[cand] > 0 /\ fTime > 0 /\ vT[cand] > fTime)
       ELSE IF vT[cand] > 0 /\ fTime > 0 /\ vT[cand] # fTime THEN vT[cand] > fTime
       ELSE IF activeTrust /\ act = cand /\ fVMI # act /\ RuntimeTargetMatchesFor(u, g, wantIP, vOwn[cand], vG[cand], vI[cand]) THEN TRUE
       ELSE IF activeTrust /\ fVMI = act /\ cand # act THEN FALSE
       ELSE IF wantIP # "none" /\ vPh[cand] = "Running" /\ RuntimeTargetMatchesFor(u, g, wantIP, vOwn[cand], vG[cand], vI[cand]) /\ fIP # wantIP THEN TRUE
       ELSE IF wantIP # "none" /\ fIP = wantIP /\ ~(vPh[cand] = "Running" /\ RuntimeTargetMatchesFor(u, g, wantIP, vOwn[cand], vG[cand], vI[cand])) /\ ~fEverActive THEN FALSE
       ELSE IF fEverActive THEN vS[cand] > fSeq
       ELSE FALSE

PodSupersedesIn(
    u, g, wantIP, act, staleSet,
    vObs, vPh, vOwn, vG, vI,
    pPh, pOwn, pG, pI, pT, pS,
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
           activeTrust == IsActiveVMITrustworthyIn(u, g, wantIP, act, staleSet, vObs, vPh, vOwn, vG, vI, pPh, pOwn, pG, pI)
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
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ candUnverified /\ fOwner = u /\ ~(activeTrust /\ act = cand /\ fVMI # act) THEN FALSE
       ELSE IF ~confirmedSame /\ ~diffOwners /\ ~failFromOther /\ candOwner = "unknown" /\ fOwner = "unknown" /\ candGen > 0 /\ fGen > 0 /\ candGen > fGen /\ (g = 0 \/ (candGen <= g /\ fGen < g)) THEN matchesTarget
       ELSE IF diffOwners THEN (pT[cand] > 0 /\ fTime > 0 /\ pT[cand] > fTime /\ (wantIP = "none" \/ pI[cand] = wantIP))
       ELSE IF ~matchesTarget THEN FALSE
       ELSE IF pT[cand] > 0 /\ fTime > 0 /\ pT[cand] # fTime THEN pT[cand] > fTime
       ELSE IF activeTrust /\ act = cand /\ fVMI # act THEN TRUE
       ELSE IF activeTrust /\ fVMI = act /\ cand # act THEN FALSE
       ELSE IF wantIP # "none" /\ fIP # wantIP THEN TRUE
       ELSE IF fEverActive THEN pS[cand] > fSeq
       ELSE FALSE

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
    u, g, wantIP, act, staleSet,
    vObs, vPh, vOwn, vG, vI, vT, vS,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive
) ==
    \/ (u # "none" /\ fOwner # "unknown" /\ fOwner # u)
    \/ (\E cand \in VMIs \ {fVMI} :
            VMIEntrySupersedesIn(
                u, g, wantIP, act, staleSet,
                vObs, vPh, vOwn, vG, vI, vT, vS,
                pPh, pOwn, pG, pI,
                fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                cand))
    \/ (\E cand \in VMIs \ {fVMI} :
            PodSupersedesIn(
                u, g, wantIP, act, staleSet,
                vObs, vPh, vOwn, vG, vI,
                pPh, pOwn, pG, pI, pT, pS,
                fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                cand, pOwn[cand], pG[cand]))

IsFailureImmediatelySupersededIn(
    u, g, wantIP, act, staleSet,
    vObs, vPh, vOwn, vG, vI, vT, vS,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive
) ==
    \/ IsDeferredFailureSupersededIn(
           u, g, wantIP, act, staleSet,
           vObs, vPh, vOwn, vG, vI, vT, vS,
           pPh, pOwn, pG, pI, pT, pS,
           fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive)
    \/ (g > 0 /\ fGen > 0 /\ fGen < g /\ ~fEverActive /\ act # fVMI)

CandidatePodDefersFailureIn(
    u, g, wantIP, act, staleSet,
    vObs, vPh, vOwn, vG, vI,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
    cand
) ==
    /\ u # "none"
    /\ fOwner = u
    /\ cand \in VMIs \ {fVMI}
    /\ cand \notin staleSet
    /\ pPh[cand] = "Running"
    /\ pOwn[cand] = "unknown"
    /\ ~vObs[cand]
    /\ ~(g > 0 /\ pG[cand] > g)
    /\ LET hypGen == IF pG[cand] = 0 THEN g ELSE pG[cand] IN
       PodSupersedesIn(
           u, g, wantIP, act, staleSet,
           vObs, vPh, vOwn, vG, vI,
           pPh, pOwn, pG, pI, pT, pS,
           fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
           cand, u, hypGen)

IsFailureDeferrableIn(
    u, g, wantIP, act, staleSet,
    vObs, vPh, vOwn, vG, vI,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive
) ==
    \E cand \in VMIs \ {fVMI} :
        CandidatePodDefersFailureIn(
            u, g, wantIP, act, staleSet,
            vObs, vPh, vOwn, vG, vI,
            pPh, pOwn, pG, pI, pT, pS,
            fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
            cand)

HasVerifiedSupersedingReplacement(
    u, g, wantIP, act, staleSet,
    vObs, vPh, vOwn, vG, vI, vT, vS,
    pPh, pOwn, pG, pI, pT, pS,
    fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive
) ==
    \E cand \in VMIs \ {fVMI} :
        /\ ((vObs[cand] /\ vOwn[cand] = u) \/ (act = cand /\ cand \notin staleSet))
        /\ (\/ VMIEntrySupersedesIn(
                   u, g, wantIP, act, staleSet,
                   vObs, vPh, vOwn, vG, vI, vT, vS,
                   pPh, pOwn, pG, pI,
                   fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                   cand)
            \/ PodSupersedesIn(
                   u, g, wantIP, act, staleSet,
                   vObs, vPh, vOwn, vG, vI,
                   pPh, pOwn, pG, pI, pT, pS,
                   fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                   cand, pOwn[cand], pG[cand]))

StepFalseDegraded(
    del, u, g, wantIP, act, staleSet,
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
                    /\ vS[cand] > fSeq
                    /\ ~(act = fVMI /\ IsActiveVMITrustworthyIn(u, g, wantIP, act, staleSet, vObs, vPh, vOwn, vG, vI, pPh, pOwn, pG, pI)))))
    \/ (~del /\ \E cand \in VMIs \ {fVMI} :
            /\ u # "none"
            /\ fOwner = u
            /\ cand \notin staleSet
            /\ pPh[cand] = "Running"
            /\ pOwn[cand] = "unknown"
            /\ ~vObs[cand]
            /\ ~(g > 0 /\ pG[cand] > g)
            /\ LET hypGen == IF pG[cand] = 0 THEN g ELSE pG[cand] IN
               PodSupersedesIn(
                   u, g, wantIP, act, staleSet,
                   vObs, vPh, vOwn, vG, vI,
                   pPh, pOwn, pG, pI, pT, pS,
                   fVMI, fOwner, fGen, fIP, fTime, fSeq, fEverActive,
                   cand, u, hypGen))

StepHighGenMasked(
    u, g, act, staleSet,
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
            /\ ~(act = c /\ c \notin staleSet)
            /\ ~(pPh[c] = "Running" /\ pOwn[c] = "unknown" /\ ~vObs[c] /\ pG[c] <= g))
    /\ ~emittedNow

StepColdHistoricalMasked(
    u, g, vPh, pPh,
    fVMI, fOwner, fGen, fEverActive, emittedNow
) ==
    /\ u # "none"
    /\ g > 0
    /\ fEverActive
    /\ fOwner = u
    /\ fGen > 0
    /\ fGen < g
    /\ (\A c \in VMIs \ {fVMI} : vPh[c] \notin LivePhases /\ pPh[c] # "Running")
    /\ ~emittedNow

StepSilentDrop(
    prevPending, nextPending, nextEmitted,
    del, u, g, wantIP, act, staleSet,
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
                u, g, wantIP, act, staleSet,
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
    /\ activeVMI = "none"
    /\ staleActiveVMIs = {}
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

HasIP1Now ==
    vmDesiredIP = "ip1" \/ staleActiveVMIs # {} \/ (\E x \in VMIs : vmiIP[x] = "ip1" \/ podIP[x] = "ip1")

HasIP2Now ==
    vmDesiredIP = "ip2" \/ (\E x \in VMIs : vmiIP[x] = "ip2" \/ podIP[x] = "ip2")

HighOrForeignNow ==
    \/ activeVMI = "v1"
    \/ staleActiveVMIs # {}
    \/ vmMaxGen = 3
    \/ vmUID = "u2"
    \/ (\E x \in VMIs :
            \/ vmiGen[x] = 3
            \/ podGen[x] = 3
            \/ vmiOwner[x] = "u2"
            \/ podOwner[x] = "u2"
            \/ (vmiObserved[x] /\ vmiOwner[x] = "unknown")
            \/ (podSeq[x] > 0 /\ podGen[x] = 0))

VMUpsert(inUID, inGen, inDesiredIP, inActiveVMI, fatalStatus) ==
    /\ ~(vmPresent /\ ~vmDeleted /\ inUID = vmUID /\ inGen = vmGen /\ inDesiredIP = vmDesiredIP /\ inActiveVMI = activeVMI /\ ~fatalStatus)
    /\ (fatalStatus => (nextSeq = 0 /\ ~emittedFatalVM))
    /\ (vmUID = "none" => inUID = "u1")
    /\ (vmUID = "u2" => inUID = "u2")
    /\ (vmDeleted => inUID # vmUID)
    /\ (inUID = "u2" => (inGen = 2 /\ inDesiredIP = "ip1" /\ inActiveVMI = "none"))
    /\ (inGen = 3 => (vmUID = "none" /\ inDesiredIP = "ip1"))
    /\ inActiveVMI \in {"none", "v1"}
    /\ inUID \in OwnerUIDs
    /\ inGen \in Gens
    /\ inDesiredIP \in IPs
    /\ fatalStatus \in BOOLEAN
    /\ LET isStaleCall == (vmPresent /\ ~vmDeleted /\ inUID = vmUID /\ inGen < vmGen) IN
       /\ (isStaleCall => ~fatalStatus)
       /\ (~isStaleCall =>
              /\ (vmPresent /\ ~vmDeleted /\ inUID = vmUID /\ inGen = vmGen =>
                     /\ inDesiredIP = vmDesiredIP
                     /\ (activeVMI = "v1" => inActiveVMI = "v1"))
              /\ (HasIP2Now => (inGen <= 2 /\ inActiveVMI = "none"))
              /\ ((HighOrForeignNow \/ ~HasIP1Now \/ inActiveVMI = "v1") => inDesiredIP = "ip1"))
    /\ LET sameUID == (vmUID = "none" \/ inUID = vmUID)
           skipOlder == (sameUID /\ vmGen > 0 /\ inGen < vmGen)
           templateChanged ==
               /\ vmPresent
               /\ sameUID
               /\ ~skipOlder
               /\ (inGen > vmGen \/ inDesiredIP # vmDesiredIP)
           nextUID == IF skipOlder THEN vmUID ELSE inUID
           nextGen == IF skipOlder THEN vmGen ELSE inGen
           nextMaxGen ==
               IF ~sameUID THEN inGen
               ELSE IF inGen > vmMaxGen THEN inGen
               ELSE vmMaxGen
           nextDesiredIP == IF skipOlder THEN vmDesiredIP ELSE inDesiredIP
           nextActive == IF skipOlder THEN activeVMI ELSE inActiveVMI
           nextStaleSet ==
               IF skipOlder THEN staleActiveVMIs
               ELSE IF ~sameUID THEN {}
               ELSE LET withPrev == IF templateChanged /\ activeVMI \in VMIs
                                    THEN staleActiveVMIs \cup {activeVMI}
                                    ELSE staleActiveVMIs
                    IN IF inActiveVMI \in VMIs /\ inActiveVMI # activeVMI
                       THEN withPrev \ {inActiveVMI}
                       ELSE withPrev
           discardedSet == {p \in pendingFailures :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               \/ (nextUID # "none" /\ fa.owner # "unknown" /\ fa.owner # nextUID)
               \/ IsDeferredFailureSupersededIn(
                      nextUID, nextGen, nextDesiredIP, nextActive, nextStaleSet,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      podPhase, podOwner, podGen, podIP, podTime, podSeq,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptSet == {p \in pendingFailures \ discardedSet :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               IsFailureDeferrableIn(
                   nextUID, nextGen, nextDesiredIP, nextActive, nextStaleSet,
                   vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP,
                   podPhase, podOwner, podGen, podIP, podTime, podSeq,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedSet == pendingFailures \ (discardedSet \cup keptSet)
           nextEmitted == (emittedDegraded \/ (flushedSet # {}))
           silentDrop == StepSilentDrop(
               pendingFailures, keptSet, nextEmitted,
               FALSE, nextUID, nextGen, nextDesiredIP, nextActive, nextStaleSet,
               vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
               podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod)
           falseDeg == \E p \in flushedSet :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               StepFalseDegraded(
                   FALSE, nextUID, nextGen, nextDesiredIP, nextActive, nextStaleSet,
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
       /\ activeVMI' = nextActive
       /\ staleActiveVMIs' = nextStaleSet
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
    /\ (nextSeq <= 1 \/ pendingFailures # {})
    /\ vmPresent' = FALSE
    /\ vmDeleted' = TRUE
    /\ pendingFailures' = {}
    /\ UNCHANGED <<
           vmUID, vmGen, vmMaxGen, vmDesiredIP, activeVMI, staleActiveVMIs,
           vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
           podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod,
           nextSeq, emittedDegraded, emittedFatalVM, auditViolation
       >>

VMIUpsert(v, inOwner, inGen, inIP, inTime, inPhase) ==
    /\ inPhase # vmiPhase[v]
    /\ vmiPhase[v] \notin InactivePhases
    /\ (vmiObserved[v] =>
           /\ inGen = vmiGen[v]
           /\ inIP = vmiIP[v]
           /\ inTime = vmiTime[v]
           /\ (vmiOwner[v] # "unknown" => inOwner = vmiOwner[v]))
    /\ (podSeq[v] > 0 =>
           /\ inIP = podIP[v]
           /\ inTime = podTime[v]
           /\ (podGen[v] > 0 => inGen = podGen[v])
           /\ (podOwner[v] # "unknown" => inOwner = podOwner[v]))
    /\ (vmiSeq[v] = 0 => (nextSeq < 2 \/ (nextSeq = 2 /\ v = "v2" /\ podSeq["v2"] > 0)))
    /\ (vmiSeq[v] = 0 /\ vmUID = "none" => nextSeq = 0)
    /\ (v = "v2" => (vmiSeq["v1"] > 0 \/ podSeq["v1"] > 0 \/ activeVMI = "v1"))
    /\ ((inGen = 3 \/ inOwner # "u1") => inIP = "ip1")
    /\ ((inOwner = "unknown" \/ (vmUID = "none" /\ ~vmiObserved[v])) => (inIP = "ip1" /\ inTime = 1))
    /\ inPhase \in {"Running", "Failed"}
    /\ v \in VMIs
    /\ inOwner \in OwnersWithUnknown
    /\ inGen \in Gens
    /\ inIP \in IPs
    /\ inTime \in TimeBuckets
    /\ (inOwner = "u2" => (vmUID # "none" \/ (\E x \in VMIs : vmiOwner[x] = "u1" \/ podOwner[x] = "u1")))
    /\ (~vmiObserved[v] /\ podSeq[v] = 0 =>
           /\ (HasIP2Now => (inOwner = "u1" /\ inGen <= 2))
           /\ ((HighOrForeignNow \/ ~HasIP1Now) => inIP = "ip1")
           /\ (inTime = 2 => \A x \in VMIs \ {v} : vmiTime[x] # 2 /\ podTime[x] # 2))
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
                      vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS,
                      podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                      v, effOwner, effGen, effIP, effTime, fSeq, wasEverActive)
           deferThis ==
               /\ isFailed
               /\ ~immSup
               /\ ~vmDeleted
               /\ IsFailureDeferrableIn(
                      vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      nextVObs, nextVPh, nextVOwn, nextVG, nextVI,
                      podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                      v, effOwner, effGen, effIP, effTime, fSeq, wasEverActive)
           emitThis == (isFailed /\ ~immSup /\ ~deferThis)
           priorPending == IF isFailed THEN pendingFailures \ {v} ELSE pendingFailures
           discardedPrior == {p \in priorPending :
               LET fa == FailureAttrsIn(p, nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS, nextEVMI, nextPOwn, nextPG, podIP, podTime, podSeq, everActivePod) IN
               \/ vmDeleted
               \/ (vmUID # "none" /\ fa.owner # "unknown" /\ fa.owner # vmUID)
               \/ IsDeferredFailureSupersededIn(
                      vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS,
                      podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptPrior == {p \in priorPending \ discardedPrior :
               LET fa == FailureAttrsIn(p, nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS, nextEVMI, nextPOwn, nextPG, podIP, podTime, podSeq, everActivePod) IN
               IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                   nextVObs, nextVPh, nextVOwn, nextVG, nextVI,
                   podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedPrior == priorPending \ (discardedPrior \cup keptPrior)
           nextPending == IF deferThis THEN keptPrior \cup {v} ELSE keptPrior
           nextEmitted == (emittedDegraded \/ emitThis \/ (flushedPrior # {}))
           falseDeg ==
               \/ (emitThis /\ StepFalseDegraded(
                      vmDeleted, vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS,
                      podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                      v, effOwner, effGen, effIP, effTime, fSeq, wasEverActive))
               \/ (\E p \in flushedPrior :
                      LET fa == FailureAttrsIn(p, nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS, nextEVMI, nextPOwn, nextPG, podIP, podTime, podSeq, everActivePod) IN
                      StepFalseDegraded(
                          vmDeleted, vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                          nextVObs, nextVPh, nextVOwn, nextVG, nextVI, nextVT, nextVS,
                          podPhase, nextPOwn, nextPG, podIP, podTime, podSeq,
                          p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive))
           highMasked ==
               /\ isFailed
               /\ StepHighGenMasked(
                      vmUID, vmGen, activeVMI, staleActiveVMIs,
                      nextVObs, nextVPh, nextVOwn, podPhase, nextPOwn, nextPG,
                      v, effOwner, effGen, emitThis)
           coldMasked ==
               /\ isFailed
               /\ StepColdHistoricalMasked(
                      vmUID, vmGen, nextVPh, podPhase,
                      v, effOwner, effGen, wasEverActive, emitThis)
           silentDrop == StepSilentDrop(
               priorPending, keptPrior, nextEmitted,
               vmDeleted, vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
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
              ELSE IF silentDrop THEN "silent_drop"
              ELSE "none"
       /\ UNCHANGED <<
              vmPresent, vmDeleted, vmUID, vmGen, vmMaxGen, vmDesiredIP, activeVMI, staleActiveVMIs,
              podPhase, podIP, podTime, podSeq, everActivePod, emittedFatalVM
          >>

VMIDelete(v) ==
    /\ v \in VMIs
    /\ vmiPhase[v] \in LivePhases
    /\ (nextSeq <= 1 \/ pendingFailures # {})
    /\ LET nextVPh == [vmiPhase EXCEPT ![v] = "Deleted"]
           discardedSet == {p \in pendingFailures :
               LET fa == FailureAttrsIn(p, vmiObserved, nextVPh, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               \/ vmDeleted
               \/ (vmUID # "none" /\ fa.owner # "unknown" /\ fa.owner # vmUID)
               \/ IsDeferredFailureSupersededIn(
                      vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      vmiObserved, nextVPh, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      podPhase, podOwner, podGen, podIP, podTime, podSeq,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptSet == {p \in pendingFailures \ discardedSet :
               LET fa == FailureAttrsIn(p, vmiObserved, nextVPh, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                   vmiObserved, nextVPh, vmiOwner, vmiGen, vmiIP,
                   podPhase, podOwner, podGen, podIP, podTime, podSeq,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedSet == pendingFailures \ (discardedSet \cup keptSet)
           nextEmitted == (emittedDegraded \/ (flushedSet # {}))
           silentDrop == StepSilentDrop(
               pendingFailures, keptSet, nextEmitted,
               vmDeleted, vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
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
              vmPresent, vmDeleted, vmUID, vmGen, vmMaxGen, vmDesiredIP, activeVMI, staleActiveVMIs,
              vmiObserved, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
              podPhase, podOwner, podGen, podIP, podTime, podSeq, everActivePod,
              nextSeq, emittedFatalVM
          >>

LauncherPodUpsert(v, inOwner, inGen, inIP, inTime, inPhase) ==
    /\ inPhase # podPhase[v]
    /\ podPhase[v] \notin InactivePhases
    /\ (podSeq[v] > 0 =>
           /\ inIP = podIP[v]
           /\ inTime = podTime[v]
           /\ (podGen[v] > 0 => inGen = podGen[v]))
    /\ (vmiObserved[v] =>
           /\ inIP = vmiIP[v]
           /\ inTime = vmiTime[v]
           /\ (inGen > 0 => inGen = vmiGen[v]))
    /\ (~vmiObserved[v] => inOwner = "unknown")
    /\ (vmiObserved[v] => inOwner \in {"unknown", vmiOwner[v]})
    /\ (podSeq[v] = 0 => nextSeq < 2)
    /\ (podSeq[v] = 0 /\ vmUID = "none" => nextSeq = 0)
    /\ (v = "v2" => (vmiSeq["v1"] > 0 \/ podSeq["v1"] > 0 \/ activeVMI = "v1"))
    /\ (vmiPhase[v] \in InactivePhases /\ podPhase[v] = "Absent" => inPhase \in TerminalPhases)
    /\ ((inGen = 3 \/ inGen = 0) => inIP = "ip1")
    /\ ((inGen = 0 \/ (vmUID = "none" /\ podSeq[v] = 0)) => (inIP = "ip1" /\ inTime = 1))
    /\ inPhase \in {"Running", "Failed"}
    /\ v \in VMIs
    /\ inGen \in GensWithZero
    /\ inIP \in IPs
    /\ inTime \in TimeBuckets
    /\ (podSeq[v] = 0 /\ HasIP2Now => (inGen >= 1 /\ inGen <= 2))
    /\ (podSeq[v] = 0 /\ ~vmiObserved[v] =>
           /\ ((HighOrForeignNow \/ ~HasIP1Now) => inIP = "ip1")
           /\ (inTime = 2 => \A x \in VMIs \ {v} : vmiTime[x] # 2 /\ podTime[x] # 2))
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
               /\ IsFailureImmediatelySupersededIn(
                      vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                      v, effOwner, effGen, inIP, refTime, fSeq, wasEverActive)
           deferThis ==
               /\ isFailed
               /\ ~immSup
               /\ ~vmDeleted
               /\ IsFailureDeferrableIn(
                      vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP,
                      nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                      v, effOwner, effGen, inIP, refTime, fSeq, wasEverActive)
           emitThis == (isFailed /\ ~immSup /\ ~deferThis)
           priorPending == IF isFailed THEN pendingFailures \ {v} ELSE pendingFailures
           discardedPrior == {p \in priorPending :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, nextEVMI, nextPOwn, nextPG, nextPI, nextPT, nextPS, nextEPod) IN
               \/ vmDeleted
               \/ (vmUID # "none" /\ fa.owner # "unknown" /\ fa.owner # vmUID)
               \/ IsDeferredFailureSupersededIn(
                      vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptPrior == {p \in priorPending \ discardedPrior :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, nextEVMI, nextPOwn, nextPG, nextPI, nextPT, nextPS, nextEPod) IN
               IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                   vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP,
                   nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedPrior == priorPending \ (discardedPrior \cup keptPrior)
           nextPending == IF deferThis THEN keptPrior \cup {v} ELSE keptPrior
           nextEmitted == (emittedDegraded \/ emitThis \/ (flushedPrior # {}))
           falseDeg ==
               \/ (emitThis /\ StepFalseDegraded(
                      vmDeleted, vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                      v, effOwner, effGen, inIP, refTime, fSeq, wasEverActive))
               \/ (\E p \in flushedPrior :
                      LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, nextEVMI, nextPOwn, nextPG, nextPI, nextPT, nextPS, nextEPod) IN
                      StepFalseDegraded(
                          vmDeleted, vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                          vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                          nextPPh, nextPOwn, nextPG, nextPI, nextPT, nextPS,
                          p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive))
           highMasked ==
               /\ isFailed
               /\ StepHighGenMasked(
                      vmUID, vmGen, activeVMI, staleActiveVMIs,
                      vmiObserved, vmiPhase, vmiOwner, nextPPh, nextPOwn, nextPG,
                      v, effOwner, effGen, emitThis)
           coldMasked ==
               /\ isFailed
               /\ StepColdHistoricalMasked(
                      vmUID, vmGen, vmiPhase, nextPPh,
                      v, effOwner, effGen, wasEverActive, emitThis)
           silentDrop == StepSilentDrop(
               priorPending, keptPrior, nextEmitted,
               vmDeleted, vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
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
              ELSE IF silentDrop THEN "silent_drop"
              ELSE "none"
       /\ UNCHANGED <<
              vmPresent, vmDeleted, vmUID, vmGen, vmMaxGen, vmDesiredIP, activeVMI, staleActiveVMIs,
              vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, emittedFatalVM
          >>

LauncherPodDelete(v) ==
    /\ v \in VMIs
    /\ podPhase[v] \in LivePhases
    /\ (nextSeq <= 1 \/ pendingFailures # {})
    /\ LET nextPPh == [podPhase EXCEPT ![v] = "Deleted"]
           discardedSet == {p \in pendingFailures :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               \/ vmDeleted
               \/ (vmUID # "none" /\ fa.owner # "unknown" /\ fa.owner # vmUID)
               \/ IsDeferredFailureSupersededIn(
                      vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                      vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                      nextPPh, podOwner, podGen, podIP, podTime, podSeq,
                      p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           keptSet == {p \in pendingFailures \ discardedSet :
               LET fa == FailureAttrsIn(p, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
               IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                   vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP,
                   nextPPh, podOwner, podGen, podIP, podTime, podSeq,
                   p, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)}
           flushedSet == pendingFailures \ (discardedSet \cup keptSet)
           nextEmitted == (emittedDegraded \/ (flushedSet # {}))
           silentDrop == StepSilentDrop(
               pendingFailures, keptSet, nextEmitted,
               vmDeleted, vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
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
              vmPresent, vmDeleted, vmUID, vmGen, vmMaxGen, vmDesiredIP, activeVMI, staleActiveVMIs,
              vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI,
              podOwner, podGen, podIP, podTime, podSeq, everActivePod,
              nextSeq, emittedFatalVM
          >>

TerminalStutter ==
    /\ UNCHANGED vars

ActiveOrFailedPhases == {"Running", "Failed"}
BoundedActiveVMIs == {"none", "v1"}

Next ==
    \/ \E u \in OwnerUIDs, g \in Gens, ip \in IPs, act \in BoundedActiveVMIs, fatal \in BOOLEAN :
           VMUpsert(u, g, ip, act, fatal)
    \/ VMDelete
    \/ \E v \in VMIs, own \in OwnersWithUnknown, g \in Gens, ip \in IPs, t \in TimeBuckets, ph \in ActiveOrFailedPhases :
           VMIUpsert(v, own, g, ip, t, ph)
    \/ \E v \in VMIs :
           VMIDelete(v)
    \/ \E v \in VMIs, own \in {"unknown"}, g \in GensWithZero, ip \in IPs, t \in TimeBuckets, ph \in ActiveOrFailedPhases :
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
    /\ activeVMI \in VMIsWithNone
    /\ staleActiveVMIs \in SUBSET VMIs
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

PendingFailuresWellFormed ==
    /\ (vmDeleted => pendingFailures = {})
    /\ \A v \in pendingFailures :
           LET fa == FailureAttrsIn(v, vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq, everActiveVMI, podOwner, podGen, podIP, podTime, podSeq, everActivePod) IN
           /\ vmUID # "none"
           /\ fa.owner = vmUID
           /\ ~IsDeferredFailureSupersededIn(
                   vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                   vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP, vmiTime, vmiSeq,
                   podPhase, podOwner, podGen, podIP, podTime, podSeq,
                   v, fa.owner, fa.gen, fa.ip, fa.time, fa.seq, fa.everActive)
           /\ IsFailureDeferrableIn(
                   vmUID, vmGen, vmDesiredIP, activeVMI, staleActiveVMIs,
                   vmiObserved, vmiPhase, vmiOwner, vmiGen, vmiIP,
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

====
