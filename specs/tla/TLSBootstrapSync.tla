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
    initPVC,
    prevPVC,
    prevOutPublished,
    prevPVCSynced

vars == <<
    initKind, phase, pvc, pvcSynced, caKeyDurable, caCrtDurable,
    leafPhase, secretKind, outConflict, outPublished, fluxCA,
    ipRotations, initPVC, prevPVC, prevOutPublished, prevPVCSynced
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
       \/ /\ initKind = "ExternalKeyless"
          /\ pvc = [ca_key |-> "Absent", ca_crt |-> "ExtA", tls_crt |-> "ExtA", tls_key |-> "ExtA"]
          /\ leafPhase \in {"PairValid", "Stale"}
          /\ secretKind \in SecretKinds
          /\ outPublished \in {"None", "ExtA"}
    /\ fluxCA = outPublished
    /\ initPVC = pvc
    /\ prevPVC = pvc
    /\ prevOutPublished = outPublished
    /\ prevPVCSynced = FALSE

DetectOutConflict ==
    /\ phase = "Idle"
    /\ outConflict
    /\ phase' = "FailedConflict"
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, pvcSynced, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

PreflightPass ==
    /\ phase = "Idle"
    /\ ~outConflict
    /\ phase' = "PreflightPassed"
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

WriteSelfCAKey ==
    /\ phase = "PreflightPassed"
    /\ initKind = "BlankSelf"
    /\ \A f \in Files : pvc[f] = "Absent"
    /\ phase' = "WritingPVC"
    /\ pvc' = [pvc EXCEPT !["ca_key"] = "Self"]
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

SyncAfterCAKey ==
    /\ phase \in {"PreflightPassed", "WritingPVC"}
    /\ initKind = "BlankSelf"
    /\ pvc["ca_key"] = "Self"
    /\ pvc["ca_crt"] = "Absent"
    /\ ~caKeyDurable
    /\ phase' = "WritingPVC"
    /\ caKeyDurable' = TRUE
    /\ pvcSynced' = TRUE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

WriteSelfCACrt ==
    /\ phase = "WritingPVC"
    /\ initKind = "BlankSelf"
    /\ pvc["ca_key"] = "Self"
    /\ caKeyDurable
    /\ pvc["ca_crt"] = "Absent"
    /\ pvc' = [pvc EXCEPT !["ca_crt"] = "Self"]
    /\ pvcSynced' = FALSE
    /\ caCrtDurable' = FALSE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, phase, caKeyDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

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
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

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
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, phase, caKeyDurable, caCrtDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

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
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, phase, caKeyDurable, caCrtDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

RejectExternalWithoutValidSecret ==
    /\ phase = "PreflightPassed"
    /\ initKind = "ExternalKeyless"
    /\ leafPhase # "PairValid"
    /\ secretKind \in {"None", "BadReplacement"}
    /\ phase' = "FailedPreserved"
    /\ pvcSynced' = FALSE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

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
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, caKeyDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

SyncAfterExtBCACrt ==
    /\ phase = "WritingPVC"
    /\ initKind = "ExternalKeyless"
    /\ pvc["ca_crt"] = "ExtB"
    /\ leafPhase = "Stale"
    /\ ~caCrtDurable
    /\ caCrtDurable' = TRUE
    /\ pvcSynced' = TRUE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, phase, pvc, caKeyDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

WriteExtBLeafCrt ==
    /\ phase = "WritingPVC"
    /\ initKind = "ExternalKeyless"
    /\ pvc["ca_crt"] = "ExtB"
    /\ caCrtDurable
    /\ leafPhase = "Stale"
    /\ pvc' = [pvc EXCEPT !["tls_crt"] = "ExtB"]
    /\ leafPhase' = "CrtOnly"
    /\ pvcSynced' = FALSE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, phase, caKeyDurable, caCrtDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

WriteExtBLeafKey ==
    /\ phase = "WritingPVC"
    /\ initKind = "ExternalKeyless"
    /\ pvc["ca_crt"] = "ExtB"
    /\ caCrtDurable
    /\ leafPhase = "CrtOnly"
    /\ pvc' = [pvc EXCEPT !["tls_key"] = "ExtB"]
    /\ leafPhase' = "PairValid"
    /\ pvcSynced' = FALSE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, phase, caKeyDurable, caCrtDurable, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

SyncPVCFail ==
    /\ \/ phase = "WritingPVC"
       \/ (phase = "PreflightPassed" /\ (leafPhase = "PairValid" \/ (initKind = "BlankSelf" /\ pvc["ca_key"] = "Self")))
    /\ phase' = "FailedSync"
    /\ pvcSynced' = FALSE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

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
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

PublishOutAndFlux ==
    /\ phase = "PVCSynced"
    /\ pvcSynced
    /\ leafPhase = "PairValid"
    /\ ~outConflict
    /\ phase' = "Published"
    /\ outPublished' = pvc["ca_crt"]
    /\ fluxCA' = pvc["ca_crt"]
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, pvcSynced, caKeyDurable, caCrtDurable, leafPhase, secretKind, outConflict, ipRotations, initPVC>>

CrashAndRestart ==
    /\ phase \in {"PreflightPassed", "WritingPVC", "PVCSynced", "FailedSync", "FailedConflict", "FailedPreserved"}
    /\ phase' = "Idle"
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ leafPhase' = IF leafPhase = "CrtOnly" THEN "Stale" ELSE leafPhase
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

ClearOutConflict ==
    /\ phase = "FailedConflict"
    /\ outConflict
    /\ outConflict' = FALSE
    /\ phase' = "Idle"
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, leafPhase, secretKind, outPublished, fluxCA, ipRotations, initPVC>>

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
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, leafPhase, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

IdempotentRestart ==
    /\ phase = "Published"
    /\ phase' = "Idle"
    /\ pvcSynced' = FALSE
    /\ caKeyDurable' = FALSE
    /\ caCrtDurable' = FALSE
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, leafPhase, secretKind, outConflict, outPublished, fluxCA, ipRotations, initPVC>>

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
    /\ prevPVC' = pvc
    /\ prevOutPublished' = outPublished
    /\ prevPVCSynced' = pvcSynced
    /\ UNCHANGED <<initKind, pvc, secretKind, outPublished, fluxCA, initPVC>>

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
    /\ initPVC \in [Files -> Vals]
    /\ prevPVC \in [Files -> Vals]
    /\ prevOutPublished \in OutVals
    /\ prevPVCSynced \in BOOLEAN

NoPublishIncompleteBundle ==
    (outPublished # "None") =>
        /\ (outPublished = "Self" =>
                (pvc["ca_crt"] = "Self" /\ pvc["tls_crt"] = "Self" /\ pvc["tls_key"] = "Self" /\ pvc["ca_key"] = "Self"))
        /\ (outPublished = "ExtB" =>
                (pvc["ca_crt"] = "ExtB" /\ pvc["tls_crt"] = "ExtB" /\ pvc["tls_key"] = "ExtB" /\ pvc["ca_key"] = "Absent"))
        /\ (outPublished = "ExtA" =>
                (pvc["ca_key"] = "Absent" /\ ((pvc["ca_crt"] = "ExtA" /\ pvc["tls_crt"] = "ExtA" /\ pvc["tls_key"] = "ExtA") \/ secretKind = "ValidKeylessB")))

PublishRequiresSyncedPVC ==
    (phase = "Published") =>
        /\ pvcSynced
        /\ prevPVCSynced
        /\ leafPhase = "PairValid"
        /\ ~outConflict
        /\ outPublished # "None"
        /\ fluxCA = outPublished
        /\ pvc["ca_crt"] = outPublished
        /\ pvc["tls_crt"] = outPublished
        /\ pvc["tls_key"] = outPublished
        /\ (outPublished = "Self" => pvc["ca_key"] = "Self")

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
        /\ fluxCA = outPublished

SyncFailureBlocksPublish ==
    phase = "FailedSync" =>
        /\ ~pvcSynced
        /\ outPublished = prevOutPublished
        /\ fluxCA = outPublished

OutConflictBlocksMutation ==
    phase = "FailedConflict" =>
        /\ outConflict
        /\ pvc = prevPVC
        /\ outPublished = prevOutPublished
        /\ fluxCA = outPublished

====
