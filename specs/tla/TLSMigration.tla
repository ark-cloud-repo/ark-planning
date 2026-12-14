---- MODULE TLSMigration ----
EXTENDS Naturals

VARIABLES
    bundleKind,
    phase,
    legacy,
    target,
    targetDirSynced,
    targetVerified,
    initLegacy,
    initTarget,
    prevLegacy,
    prevCleanupAllowed

vars == <<bundleKind, phase, legacy, target, targetDirSynced, targetVerified, initLegacy, initTarget, prevLegacy, prevCleanupAllowed>>

Files == {"ca_crt", "ca_key", "tls_crt", "tls_key"}
BundleKinds == {"Full", "Keyless"}
Phases == {"Idle", "Copying", "TargetVerified", "CleaningLegacy", "Done", "ConflictFailed"}

RequiredFiles(k) == IF k = "Full" THEN Files ELSE {"ca_crt", "tls_crt", "tls_key"}
Req == RequiredFiles(bundleKind)

TargetHasConflict == \E f \in Files : target[f] = "B"
InitTargetHasConflict == \E f \in Files : initTarget[f] = "B"
LegacyCompleteA == \A f \in Req : legacy[f] = "A"
LegacyAnyPresent == \E f \in Files : legacy[f] = "A"
LegacyAllDeleted == \A f \in Files : legacy[f] = "Absent"
TargetCompleteA == (\A f \in Req : target[f] = "A") /\ (\A f \in Files \ Req : target[f] = "Absent")
CleanupAllowed == phase = "CleaningLegacy" /\ targetDirSynced /\ targetVerified /\ TargetCompleteA /\ ~TargetHasConflict

Init ==
    /\ bundleKind \in BundleKinds
    /\ phase = "Idle"
    /\ legacy \in [Files -> {"Absent", "A"}]
    /\ target \in [Files -> {"Absent", "A", "B"}]
    /\ \A f \in Files \ Req : legacy[f] = "Absent" /\ target[f] # "A"
    /\ LegacyCompleteA \/ TargetCompleteA
    /\ targetDirSynced = FALSE
    /\ targetVerified = FALSE
    /\ initLegacy = legacy
    /\ initTarget = target
    /\ prevLegacy = legacy
    /\ prevCleanupAllowed = FALSE

DetectConflict ==
    /\ phase = "Idle"
    /\ LegacyAnyPresent
    /\ TargetHasConflict
    /\ phase' = "ConflictFailed"
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, legacy, target, targetDirSynced, targetVerified, initLegacy, initTarget>>

PreflightPass ==
    /\ phase = "Idle"
    /\ LegacyAnyPresent
    /\ ~TargetHasConflict
    /\ \A f \in Req : legacy[f] = "A" \/ target[f] = "A"
    /\ (\E f \in Req : target[f] = "A" /\ legacy[f] = "Absent") => TargetCompleteA
    /\ phase' = "Copying"
    /\ targetDirSynced' = FALSE
    /\ targetVerified' = FALSE
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, legacy, target, initLegacy, initTarget>>

CopyFile(f) ==
    /\ f \in Req
    /\ phase = "Copying"
    /\ legacy[f] = "A"
    /\ target[f] = "Absent"
    /\ target' = [target EXCEPT ![f] = "A"]
    /\ targetDirSynced' = FALSE
    /\ targetVerified' = FALSE
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, phase, legacy, initLegacy, initTarget>>

SyncAndVerifyTarget ==
    /\ phase = "Copying"
    /\ TargetCompleteA
    /\ ~TargetHasConflict
    /\ targetDirSynced' = TRUE
    /\ targetVerified' = TRUE
    /\ phase' = "TargetVerified"
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, legacy, target, initLegacy, initTarget>>

StartCleanup ==
    /\ phase = "TargetVerified"
    /\ targetDirSynced
    /\ targetVerified
    /\ TargetCompleteA
    /\ phase' = "CleaningLegacy"
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, legacy, target, targetDirSynced, targetVerified, initLegacy, initTarget>>

RemoveLegacyFile(f) ==
    /\ f \in Req
    /\ phase = "CleaningLegacy"
    /\ targetDirSynced
    /\ targetVerified
    /\ TargetCompleteA
    /\ legacy[f] = "A"
    /\ legacy' = [legacy EXCEPT ![f] = "Absent"]
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, phase, target, targetDirSynced, targetVerified, initLegacy, initTarget>>

FinishCleanup ==
    /\ phase = "CleaningLegacy"
    /\ LegacyAllDeleted
    /\ TargetCompleteA
    /\ phase' = "Done"
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, legacy, target, targetDirSynced, targetVerified, initLegacy, initTarget>>

CrashAndRestart ==
    /\ phase \in {"Copying", "TargetVerified", "CleaningLegacy", "ConflictFailed"}
    /\ phase' = "Idle"
    /\ targetDirSynced' = FALSE
    /\ targetVerified' = FALSE
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, legacy, target, initLegacy, initTarget>>

IdempotentRestart ==
    /\ phase = "Done"
    /\ LegacyAllDeleted
    /\ TargetCompleteA
    /\ phase' = "Idle"
    /\ targetDirSynced' = FALSE
    /\ targetVerified' = FALSE
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, legacy, target, initLegacy, initTarget>>

NoopAlreadyMigrated ==
    /\ phase = "Idle"
    /\ LegacyAllDeleted
    /\ TargetCompleteA
    /\ phase' = "Done"
    /\ prevLegacy' = legacy
    /\ prevCleanupAllowed' = CleanupAllowed
    /\ UNCHANGED <<bundleKind, legacy, target, targetDirSynced, targetVerified, initLegacy, initTarget>>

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
    /\ initLegacy \in [Files -> {"Absent", "A"}]
    /\ initTarget \in [Files -> {"Absent", "A", "B"}]
    /\ prevLegacy \in [Files -> {"Absent", "A"}]
    /\ prevCleanupAllowed \in BOOLEAN

NeverLoseRequiredBundle ==
    \A f \in Req : legacy[f] = "A" \/ target[f] = "A"

NoDeleteBeforeTargetVerified ==
    (\E f \in Req : legacy[f] = "Absent") => (TargetCompleteA /\ ~TargetHasConflict)

NoDeleteDuringConflict ==
    InitTargetHasConflict => (legacy = initLegacy /\ target = initTarget)

ConflictBlocksMutation ==
    /\ (InitTargetHasConflict => (legacy = initLegacy /\ target = initTarget))
    /\ (TargetHasConflict => (legacy = initLegacy /\ target = initTarget /\ LegacyCompleteA))
    /\ (phase = "ConflictFailed" => (TargetHasConflict /\ legacy = initLegacy /\ target = initTarget /\ LegacyCompleteA))
    /\ (phase \in {"Copying", "TargetVerified", "CleaningLegacy", "Done"} => (~InitTargetHasConflict /\ ~TargetHasConflict))

CleanupRequiresSyncAndVerify ==
    phase = "CleaningLegacy" => (targetDirSynced /\ targetVerified /\ TargetCompleteA)

DoneGuaranteesBundleIdentityPreserved ==
    phase = "Done" => (TargetCompleteA /\ LegacyAllDeleted /\ ~TargetHasConflict)

KeylessNeverHasACaKey ==
    bundleKind = "Keyless" => (legacy["ca_key"] = "Absent" /\ target["ca_key"] # "A")

LegacyDeleteRequiresPrevCleanupAllowed ==
    (\E f \in Files : prevLegacy[f] = "A" /\ legacy[f] = "Absent") => prevCleanupAllowed

====
