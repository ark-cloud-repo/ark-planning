---- MODULE TLSMigration ----
EXTENDS Naturals

VARIABLES
    bundleKind,
    phase,
    legacy,
    target,
    targetDirSynced,
    targetVerified

vars == <<bundleKind, phase, legacy, target, targetDirSynced, targetVerified>>

Files == {"ca_crt", "ca_key", "tls_crt", "tls_key"}
BundleKinds == {"Full", "Keyless"}
Phases == {"Idle", "Copying", "TargetVerified", "CleaningLegacy", "Done", "ConflictFailed"}

RequiredFiles(k) == IF k = "Full" THEN Files ELSE {"ca_crt", "tls_crt", "tls_key"}
Req == RequiredFiles(bundleKind)

TargetHasConflict == \E f \in Files : target[f] = "B"
LegacyCompleteA == \A f \in Req : legacy[f] = "A"
LegacyAnyPresent == \E f \in Files : legacy[f] = "A"
LegacyAllDeleted == \A f \in Files : legacy[f] = "Absent"
TargetCompleteA == (\A f \in Req : target[f] = "A") /\ (\A f \in Files \ Req : target[f] = "Absent")

Init ==
    /\ bundleKind \in BundleKinds
    /\ phase = "Idle"
    /\ legacy \in [Files -> {"Absent", "A"}]
    /\ target \in [Files -> {"Absent", "A", "B"}]
    /\ \A f \in Files \ Req : legacy[f] = "Absent" /\ target[f] # "A"
    /\ LegacyCompleteA \/ TargetCompleteA
    /\ targetDirSynced = FALSE
    /\ targetVerified = FALSE

DetectConflict ==
    /\ phase = "Idle"
    /\ LegacyAnyPresent
    /\ TargetHasConflict
    /\ phase' = "ConflictFailed"
    /\ UNCHANGED <<bundleKind, legacy, target, targetDirSynced, targetVerified>>

PreflightPass ==
    /\ phase = "Idle"
    /\ LegacyAnyPresent
    /\ ~TargetHasConflict
    /\ \A f \in Req : legacy[f] = "A" \/ target[f] = "A"
    /\ (\E f \in Req : target[f] = "A" /\ legacy[f] = "Absent") => TargetCompleteA
    /\ phase' = "Copying"
    /\ targetDirSynced' = FALSE
    /\ targetVerified' = FALSE
    /\ UNCHANGED <<bundleKind, legacy, target>>

CopyFile(f) ==
    /\ f \in Req
    /\ phase = "Copying"
    /\ legacy[f] = "A"
    /\ target[f] = "Absent"
    /\ target' = [target EXCEPT ![f] = "A"]
    /\ targetDirSynced' = FALSE
    /\ targetVerified' = FALSE
    /\ UNCHANGED <<bundleKind, phase, legacy>>

SyncAndVerifyTarget ==
    /\ phase = "Copying"
    /\ TargetCompleteA
    /\ ~TargetHasConflict
    /\ targetDirSynced' = TRUE
    /\ targetVerified' = TRUE
    /\ phase' = "TargetVerified"
    /\ UNCHANGED <<bundleKind, legacy, target>>

StartCleanup ==
    /\ phase = "TargetVerified"
    /\ targetDirSynced
    /\ targetVerified
    /\ TargetCompleteA
    /\ phase' = "CleaningLegacy"
    /\ UNCHANGED <<bundleKind, legacy, target, targetDirSynced, targetVerified>>

RemoveLegacyFile(f) ==
    /\ f \in Req
    /\ phase = "CleaningLegacy"
    /\ targetDirSynced
    /\ targetVerified
    /\ TargetCompleteA
    /\ legacy[f] = "A"
    /\ legacy' = [legacy EXCEPT ![f] = "Absent"]
    /\ UNCHANGED <<bundleKind, phase, target, targetDirSynced, targetVerified>>

FinishCleanup ==
    /\ phase = "CleaningLegacy"
    /\ LegacyAllDeleted
    /\ TargetCompleteA
    /\ phase' = "Done"
    /\ UNCHANGED <<bundleKind, legacy, target, targetDirSynced, targetVerified>>

CrashAndRestart ==
    /\ phase \in {"Copying", "TargetVerified", "CleaningLegacy", "ConflictFailed"}
    /\ phase' = "Idle"
    /\ targetDirSynced' = FALSE
    /\ targetVerified' = FALSE
    /\ UNCHANGED <<bundleKind, legacy, target>>

IdempotentRestart ==
    /\ phase = "Done"
    /\ LegacyAllDeleted
    /\ TargetCompleteA
    /\ phase' = "Idle"
    /\ targetDirSynced' = FALSE
    /\ targetVerified' = FALSE
    /\ UNCHANGED <<bundleKind, legacy, target>>

NoopAlreadyMigrated ==
    /\ phase = "Idle"
    /\ LegacyAllDeleted
    /\ TargetCompleteA
    /\ phase' = "Done"
    /\ UNCHANGED <<bundleKind, legacy, target, targetDirSynced, targetVerified>>

TerminalStutter ==
    /\ phase \in {"Done", "ConflictFailed"}
    /\ UNCHANGED vars

Next ==
    \/ DetectConflict
    \/ PreflightPass
    \/ (\E f \in Files : CopyFile(f))
    \/ SyncAndVerifyTarget
    \/ StartCleanup
    \/ (\E f \in Files : RemoveLegacyFile(f))
    \/ FinishCleanup
    \/ CrashAndRestart
    \/ IdempotentRestart
    \/ NoopAlreadyMigrated
    \/ TerminalStutter

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ bundleKind \in BundleKinds
    /\ phase \in Phases
    /\ legacy \in [Files -> {"Absent", "A"}]
    /\ target \in [Files -> {"Absent", "A", "B"}]
    /\ targetDirSynced \in BOOLEAN
    /\ targetVerified \in BOOLEAN

NeverLoseRequiredBundle ==
    \A f \in Req : legacy[f] = "A" \/ target[f] = "A"

NoDeleteBeforeTargetVerified ==
    (\E f \in Req : legacy[f] = "Absent") => (TargetCompleteA /\ ~TargetHasConflict)

NoDeleteDuringConflict ==
    TargetHasConflict => LegacyCompleteA

ConflictBlocksMutation ==
    /\ (phase = "ConflictFailed" => (TargetHasConflict /\ LegacyCompleteA))
    /\ (phase \in {"Copying", "TargetVerified", "CleaningLegacy", "Done"} => ~TargetHasConflict)

CleanupRequiresSyncAndVerify ==
    phase = "CleaningLegacy" => (targetDirSynced /\ targetVerified /\ TargetCompleteA)

DoneGuaranteesBundleIdentityPreserved ==
    phase = "Done" => (TargetCompleteA /\ LegacyAllDeleted /\ ~TargetHasConflict)

KeylessNeverHasACaKey ==
    bundleKind = "Keyless" => (legacy["ca_key"] = "Absent" /\ target["ca_key"] # "A")

====
