---- MODULE TLSBootstrapSync ----
EXTENDS Naturals

VARIABLES
    initKind,
    phase,
    pvc,
    pvcSynced,
    caKeyDurable,
    caCrtDurable,
    leafPhase,
    secretKind,
    outConflict,
    outPublished,
    fluxCA,
    ipRotations,
    pvcLeafGen,
    outLeafGen,
    initPVC,
    prevPhase,
    prevPVC,
    prevOutPublished,
    prevFluxCA,
    prevOutLeafGen,
    prevPVCSynced,
    prevCAKeyDurable,
    prevCACrtDurable,
    prevLeafPhase

vars == <<
    initKind, phase, pvc, pvcSynced, caKeyDurable, caCrtDurable,
    leafPhase, secretKind, outConflict, outPublished, fluxCA,
    ipRotations, pvcLeafGen, outLeafGen, initPVC,
    prevPhase, prevPVC, prevOutPublished, prevFluxCA, prevOutLeafGen,
    prevPVCSynced, prevCAKeyDurable, prevCACrtDurable, prevLeafPhase
>>

Files == {"ca_key", "ca_crt", "tls_crt", "tls_key"}
InitKinds == {"BlankSelf", "ExternalKeyless"}
Phases == {
    "Idle", "PreflightPassed", "WritingPVC", "PVCSynced",
    "Published", "FailedPreserved", "FailedConflict", "FailedSync"
}
Vals == {"Absent", "Self", "ExtA", "ExtB"}
OutVals == {"None", "Self", "ExtA", "ExtB"}
LeafPhases == {"None", "CrtOnly", "PairValid", "Stale"}
SecretKinds == {"None", "BadReplacement", "ValidKeylessB"}
LeafGens == {0, 1, 2}

RecordPrev ==
    /\ prevPhase' = phase
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevFluxCA' = fluxCA
    /\ prevOutLeafGen' = outLeafGen
    /\ prevPVCSynced' = pvcSynced
    /\ prevCAKeyDurable' = caKeyDurable
    /\ prevCACrtDurable' = caCrtDurable
    /\ prevLeafPhase' = leafPhase

Init ==
    /\ phase = "Idle"
    /\ pvcSynced = FALSE
    /\ caKeyDurable = FALSE
    /\ caCrtDurable = FALSE
    /\ ipRotations = 0
    /\ outConflict \in {FALSE, TRUE}
    /\ \/ /\ initKind = "BlankSelf"
          /\ pvc = [f \in Files |-> "Absent"]
          /\ leafPhase = "None"
          /\ secretKind = "None"
          /\ outPublished = "None"
          /\ pvcLeafGen = 0
          /\ outLeafGen = 0
       \/ /\ initKind = "ExternalKeyless"
          /\ pvc = [ca_key |-> "Absent", ca_crt |-> "ExtA", tls_crt |-> "ExtA", tls_key |-> "ExtA"]
          /\ leafPhase \in {"PairValid", "Stale"}
          /\ secretKind \in SecretKinds
          /\ outPublished \in {"None", "ExtA"}
          /\ pvcLeafGen = 1
          /\ outLeafGen = IF outPublished = "ExtA" THEN 1 ELSE 0
    /\ fluxCA = outPublished
    /\ initPVC = pvc
    /\ prevPhase = phase
    /\ prevPVC = pvc
    /\ prevOutPublished = outPublished
    /\ prevFluxCA = fluxCA
    /\ prevOutLeafGen = outLeafGen
    /\ prevPVCSynced = FALSE
    /\ prevCAKeyDurable = FALSE
    /\ prevCACrtDurable = FALSE
    /\ prevLeafPhase = leafPhase

DetectOutConflict ==
    /\ phase = "Idle"
    /\ outConflict
    /\ phase' = "FailedConflict"
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, pvcSynced, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

PreflightPass ==
    /\ phase = "Idle"
    /\ ~outConflict
    /\ phase' = "PreflightPassed"
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

WriteSelfCAKey ==
    /\ phase = "PreflightPassed"
    /\ initKind = "BlankSelf"
    /\ \A f \in Files : pvc[f] = "Absent"
    /\ phase' = "WritingPVC"
    /\ pvc' = [pvc EXCEPT !["ca_key"] = "Self"]
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

SyncAfterCAKey ==
    /\ phase \in {"PreflightPassed", "WritingPVC"}
    /\ initKind = "BlankSelf"
    /\ pvc["ca_key"] = "Self"
    /\ pvc["ca_crt"] = "Absent"
    /\ ~caKeyDurable
    /\ phase' = "WritingPVC"
    /\ caKeyDurable' = TRUE
    /\ pvcSynced' = TRUE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

WriteSelfCACrt ==
    /\ phase = "WritingPVC"
    /\ initKind = "BlankSelf"
    /\ pvc["ca_key"] = "Self"
    /\ caKeyDurable
    /\ pvc["ca_crt"] = "Absent"
    /\ pvc' = [pvc EXCEPT !["ca_crt"] = "Self"]
    /\ pvcSynced' = FALSE
    /\ caCrtDurable' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, phase, caKeyDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

SyncAfterCACrt ==
    /\ phase \in {"PreflightPassed", "WritingPVC"}
    /\ initKind = "BlankSelf"
    /\ pvc["ca_key"] = "Self"
    /\ pvc["ca_crt"] = "Self"
    /\ leafPhase # "PairValid"
    /\ ~caCrtDurable
    /\ phase' = "WritingPVC"
    /\ caKeyDurable' = TRUE
    /\ caCrtDurable' = TRUE
    /\ pvcSynced' = TRUE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

WriteSelfLeafCrt ==
    /\ phase = "WritingPVC"
    /\ initKind = "BlankSelf"
    /\ pvc["ca_key"] = "Self"
    /\ pvc["ca_crt"] = "Self"
    /\ caCrtDurable
    /\ leafPhase \in {"None", "Stale"}
    /\ pvc' = [pvc EXCEPT !["tls_crt"] = "Self"]
    /\ leafPhase' = "CrtOnly"
    /\ pvcSynced' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, phase, caKeyDurable, caCrtDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

WriteSelfLeafKey ==
    /\ phase = "WritingPVC"
    /\ initKind = "BlankSelf"
    /\ pvc["ca_key"] = "Self"
    /\ pvc["ca_crt"] = "Self"
    /\ caCrtDurable
    /\ leafPhase = "CrtOnly"
    /\ pvc' = [pvc EXCEPT !["tls_key"] = "Self"]
    /\ leafPhase' = "PairValid"
    /\ pvcSynced' = FALSE
    /\ pvcLeafGen' = ipRotations + 1
    /\ RecordPrev
    /\ UNCHANGED <<initKind, phase, caKeyDurable, caCrtDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, outLeafGen, initPVC>>

RejectExternalWithoutValidSecret ==
    /\ phase = "PreflightPassed"
    /\ initKind = "ExternalKeyless"
    /\ leafPhase # "PairValid"
    /\ secretKind \in {"None", "BadReplacement"}
    /\ phase' = "FailedPreserved"
    /\ pvcSynced' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

WriteExtBCACrt ==
    /\ phase = "PreflightPassed"
    /\ initKind = "ExternalKeyless"
    /\ leafPhase # "PairValid"
    /\ secretKind = "ValidKeylessB"
    /\ phase' = "WritingPVC"
    /\ pvc' = [pvc EXCEPT !["ca_crt"] = "ExtB"]
    /\ leafPhase' = "Stale"
    /\ pvcSynced' = FALSE
    /\ caCrtDurable' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, caKeyDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

SyncAfterExtBCACrt ==
    /\ phase = "WritingPVC"
    /\ initKind = "ExternalKeyless"
    /\ pvc["ca_crt"] = "ExtB"
    /\ leafPhase = "Stale"
    /\ ~caCrtDurable
    /\ caCrtDurable' = TRUE
    /\ pvcSynced' = TRUE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, phase, pvc, caKeyDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

WriteExtBLeafCrt ==
    /\ phase = "WritingPVC"
    /\ initKind = "ExternalKeyless"
    /\ pvc["ca_crt"] = "ExtB"
    /\ caCrtDurable
    /\ leafPhase = "Stale"
    /\ pvc' = [pvc EXCEPT !["tls_crt"] = "ExtB"]
    /\ leafPhase' = "CrtOnly"
    /\ pvcSynced' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, phase, caKeyDurable, caCrtDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

WriteExtBLeafKey ==
    /\ phase = "WritingPVC"
    /\ initKind = "ExternalKeyless"
    /\ pvc["ca_crt"] = "ExtB"
    /\ caCrtDurable
    /\ leafPhase = "CrtOnly"
    /\ pvc' = [pvc EXCEPT !["tls_key"] = "ExtB"]
    /\ leafPhase' = "PairValid"
    /\ pvcSynced' = FALSE
    /\ pvcLeafGen' = 2
    /\ RecordPrev
    /\ UNCHANGED <<initKind, phase, caKeyDurable, caCrtDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, outLeafGen, initPVC>>

SyncPVCFail ==
    /\ \/ phase = "WritingPVC"
       \/ (phase = "PreflightPassed" /\ (leafPhase = "PairValid" \/ (initKind = "BlankSelf" /\ pvc["ca_key"] = "Self")))
    /\ phase' = "FailedSync"
    /\ pvcSynced' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

SyncAndVerifyPVC ==
    /\ phase \in {"PreflightPassed", "WritingPVC"}
    /\ leafPhase = "PairValid"
    /\ pvc["ca_crt"] \in {"Self", "ExtA", "ExtB"}
    /\ pvc["tls_crt"] = pvc["ca_crt"]
    /\ pvc["tls_key"] = pvc["ca_crt"]
    /\ (pvc["ca_crt"] = "Self") => (pvc["ca_key"] = "Self")
    /\ (pvc["ca_crt"] \in {"ExtA", "ExtB"}) => (pvc["ca_key"] = "Absent")
    /\ phase' = "PVCSynced"
    /\ pvcSynced' = TRUE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

PublishOutAndFlux ==
    /\ phase = "PVCSynced"
    /\ pvcSynced
    /\ leafPhase = "PairValid"
    /\ ~outConflict
    /\ pvcLeafGen > 0
    /\ phase' = "Published"
    /\ outPublished' = pvc["ca_crt"]
    /\ fluxCA' = pvc["ca_crt"]
    /\ outLeafGen' = pvcLeafGen
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, pvcSynced, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, ipRotations, pvcLeafGen, initPVC>>

CrashAndRestart ==
    /\ phase \in {"PreflightPassed", "WritingPVC", "PVCSynced", "FailedSync", "FailedConflict", "FailedPreserved"}
    /\ phase' = "Idle"
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ leafPhase' = IF leafPhase = "CrtOnly" THEN "Stale" ELSE leafPhase
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

ClearOutConflict ==
    /\ phase = "FailedConflict"
    /\ outConflict
    /\ outConflict' = FALSE
    /\ phase' = "Idle"
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, leafPhase, secretKind, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

SwitchSecret(s) ==
    /\ phase = "FailedPreserved"
    /\ initKind = "ExternalKeyless"
    /\ \/ (secretKind = "None" /\ s \in {"BadReplacement", "ValidKeylessB"})
       \/ (secretKind = "BadReplacement" /\ s = "ValidKeylessB")
    /\ secretKind' = s
    /\ phase' = "Idle"
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, leafPhase, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

IdempotentRestart ==
    /\ phase = "Published"
    /\ phase' = "Idle"
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, pvcLeafGen, outLeafGen, initPVC>>

RotateNodeIP(conflict) ==
    /\ phase = "Published"
    /\ initKind = "BlankSelf"
    /\ pvc["ca_key"] = "Self"
    /\ ipRotations < 1
    /\ conflict \in {FALSE, TRUE}
    /\ phase' = "Idle"
    /\ leafPhase' = "Stale"
    /\ ipRotations' = ipRotations + 1
    /\ outConflict' = conflict
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ RecordPrev
    /\ UNCHANGED <<initKind, pvc, secretKind, outPublished, fluxCA, pvcLeafGen, outLeafGen, initPVC>>

TerminalStutter ==
    /\ phase \in {"Published", "FailedPreserved", "FailedConflict", "FailedSync"}
    /\ UNCHANGED vars

Next ==
    \/ DetectOutConflict
    \/ PreflightPass
    \/ WriteSelfCAKey
    \/ SyncAfterCAKey
    \/ WriteSelfCACrt
    \/ SyncAfterCACrt
    \/ WriteSelfLeafCrt
    \/ WriteSelfLeafKey
    \/ RejectExternalWithoutValidSecret
    \/ WriteExtBCACrt
    \/ SyncAfterExtBCACrt
    \/ WriteExtBLeafCrt
    \/ WriteExtBLeafKey
    \/ SyncPVCFail
    \/ SyncAndVerifyPVC
    \/ PublishOutAndFlux
    \/ CrashAndRestart
    \/ ClearOutConflict
    \/ (\E s \in SecretKinds : SwitchSecret(s))
    \/ IdempotentRestart
    \/ (\E c \in {FALSE, TRUE} : RotateNodeIP(c))
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ initKind \in InitKinds
    /\ phase \in Phases
    /\ pvc \in [Files -> Vals]
    /\ pvcSynced \in BOOLEAN
    /\ caKeyDurable \in BOOLEAN
    /\ caCrtDurable \in BOOLEAN
    /\ leafPhase \in LeafPhases
    /\ secretKind \in SecretKinds
    /\ outConflict \in BOOLEAN
    /\ outPublished \in OutVals
    /\ fluxCA \in OutVals
    /\ ipRotations \in {0, 1}
    /\ pvcLeafGen \in LeafGens
    /\ outLeafGen \in LeafGens
    /\ initPVC \in [Files -> Vals]
    /\ prevPhase \in Phases
    /\ prevPVC \in [Files -> Vals]
    /\ prevOutPublished \in OutVals
    /\ prevFluxCA \in OutVals
    /\ prevOutLeafGen \in LeafGens
    /\ prevPVCSynced \in BOOLEAN
    /\ prevCAKeyDurable \in BOOLEAN
    /\ prevCACrtDurable \in BOOLEAN
    /\ prevLeafPhase \in LeafPhases

NoPublishIncompleteBundle ==
    /\ (outPublished = "None" <=> outLeafGen = 0)
    /\ (outPublished # "None") =>
        /\ outLeafGen > 0
        /\ outLeafGen <= pvcLeafGen
        /\ (outPublished = "Self" =>
                (pvc["ca_crt"] = "Self" /\ pvc["tls_crt"] = "Self" /\ pvc["tls_key"] = "Self" /\ pvc["ca_key"] = "Self"))
        /\ (outPublished = "ExtB" =>
                (pvc["ca_crt"] = "ExtB" /\ pvc["tls_crt"] = "ExtB" /\ pvc["tls_key"] = "ExtB" /\ pvc["ca_key"] = "Absent"))
        /\ (outPublished = "ExtA" =>
                (pvc["ca_key"] = "Absent" /\ ((pvc["ca_crt"] = "ExtA" /\ pvc["tls_crt"] = "ExtA" /\ pvc["tls_key"] = "ExtA") \/ secretKind = "ValidKeylessB")))

PublishRequiresSyncedPVC ==
    /\ ((phase = "Published") =>
        /\ prevPhase = "PVCSynced"
        /\ pvcSynced
        /\ prevPVCSynced
        /\ leafPhase = "PairValid"
        /\ ~outConflict
        /\ outPublished # "None"
        /\ fluxCA = outPublished
        /\ outLeafGen = pvcLeafGen
        /\ outLeafGen > 0
        /\ pvc["ca_crt"] = outPublished
        /\ pvc["tls_crt"] = outPublished
        /\ pvc["tls_key"] = outPublished
        /\ (outPublished = "Self" => pvc["ca_key"] = "Self"))
    /\ ((outPublished # prevOutPublished \/ fluxCA # prevFluxCA \/ outLeafGen # prevOutLeafGen) =>
        /\ phase = "Published"
        /\ prevPhase = "PVCSynced"
        /\ pvcSynced
        /\ prevPVCSynced
        /\ leafPhase = "PairValid"
        /\ ~outConflict
        /\ outPublished # "None"
        /\ fluxCA = outPublished
        /\ outLeafGen = pvcLeafGen
        /\ outLeafGen > 0)

DurableBootstrapOrdering ==
    /\ ((initKind = "BlankSelf" /\ pvc["ca_crt"] # prevPVC["ca_crt"]) =>
        /\ pvc["ca_crt"] = "Self"
        /\ prevPVC["ca_key"] = "Self"
        /\ prevCAKeyDurable
        /\ caKeyDurable
        /\ prevPVCSynced)
    /\ ((pvc["tls_crt"] # prevPVC["tls_crt"] \/ (leafPhase = "CrtOnly" /\ prevLeafPhase # "CrtOnly")) =>
        /\ leafPhase = "CrtOnly"
        /\ prevCACrtDurable
        /\ caCrtDurable
        /\ prevPVCSynced
        /\ (initKind = "BlankSelf" =>
                prevPVC["ca_key"] = "Self" /\ prevPVC["ca_crt"] = "Self" /\ prevCAKeyDurable /\ caKeyDurable)
        /\ (initKind = "ExternalKeyless" =>
                prevPVC["ca_crt"] = "ExtB"))
    /\ ((pvc["tls_key"] # prevPVC["tls_key"] \/ (leafPhase = "PairValid" /\ prevLeafPhase = "CrtOnly")) =>
        /\ leafPhase = "PairValid"
        /\ prevLeafPhase = "CrtOnly"
        /\ prevCACrtDurable
        /\ caCrtDurable
        /\ (initKind = "BlankSelf" =>
                prevPVC["ca_key"] = "Self" /\ prevPVC["ca_crt"] = "Self" /\ prevCAKeyDurable /\ caKeyDurable)
        /\ (initKind = "ExternalKeyless" =>
                prevPVC["ca_crt"] = "ExtB"))

SelfBootstrapNeverKeyless ==
    initKind = "BlankSelf" =>
        /\ (pvc["ca_crt"] # "Absent" => pvc["ca_key"] = "Self")
        /\ (pvc["tls_crt"] # "Absent" => pvc["ca_key"] = "Self" /\ pvc["ca_crt"] = "Self")
        /\ (pvc["tls_key"] # "Absent" => pvc["ca_key"] = "Self" /\ pvc["ca_crt"] = "Self")
        /\ (outPublished # "None" => outPublished = "Self" /\ pvc["ca_key"] = "Self")

ExternalKeylessCAPreserved ==
    (initKind = "ExternalKeyless" /\ secretKind # "ValidKeylessB") =>
        /\ pvc = initPVC
        /\ pvc["ca_key"] = "Absent"
        /\ outPublished \in {"None", "ExtA"}
        /\ fluxCA = outPublished

KeylessNeverHasCAKey ==
    initKind = "ExternalKeyless" => pvc["ca_key"] = "Absent"

FailedPreservedLeavesStateIntact ==
    phase = "FailedPreserved" =>
        /\ initKind = "ExternalKeyless"
        /\ secretKind \in {"None", "BadReplacement"}
        /\ pvc = initPVC
        /\ pvc = prevPVC
        /\ outPublished = prevOutPublished
        /\ fluxCA = prevFluxCA
        /\ outLeafGen = prevOutLeafGen
        /\ fluxCA = outPublished

SyncFailureBlocksPublish ==
    phase = "FailedSync" =>
        /\ ~pvcSynced
        /\ outPublished = prevOutPublished
        /\ fluxCA = prevFluxCA
        /\ outLeafGen = prevOutLeafGen
        /\ fluxCA = outPublished

OutConflictBlocksMutation ==
    phase = "FailedConflict" =>
        /\ outConflict
        /\ pvc = prevPVC
        /\ outPublished = prevOutPublished
        /\ fluxCA = prevFluxCA
        /\ outLeafGen = prevOutLeafGen
        /\ fluxCA = outPublished

====