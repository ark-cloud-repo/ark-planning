---- MODULE FluxWebhookRefresh ----
EXTENDS Naturals

VARIABLES
    webhookMode,
    hasPrimary,
    k8sPath,
    cachedPath,
    cacheGen,
    everCachedH2,
    phase,
    commitKind,
    priOutcome,
    secAttempted,
    secOutcome,
    obsGen,
    startK8sPath,
    usedPath,
    usedGen,
    patchCount,
    getCount,
    postCount,
    post404Count,
    refreshCount,
    lastPriErr,
    lastSecErr,
    warning,
    warnToken,
    result,
    errToken

vars == <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, phase, commitKind, priOutcome, secAttempted, secOutcome, obsGen, startK8sPath, usedPath, usedGen, patchCount, getCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

Callers == {"c1", "c2"}
WebhookModes == {"dynamic", "static"}
ReceiverPaths == {"h1", "h2"}
CacheValues == {"empty", "h1", "h2"}
MaxCacheGen == 6
Phases == {"Idle", "Primary", "SecondaryReady", "GetInFlight", "Posting", "NeedRefresh404", "Finalizing", "Done"}
CommitKinds == {"none", "core_only", "tenant"}
PriOutcomes == {"None", "Skipped", "OK", "Fail", "SubTimeout"}
SecOutcomes == {"None", "OK", "Fail"}
UsedPaths == {"none", "static", "h1", "h2"}
Warnings == {"none", "primary_warn", "secondary_warn"}
Results == {"none", "ok", "err_primary", "err_secondary", "err_joined"}

SafeDiagTokens == {
    "none",
    "patch_err",
    "patch_timeout",
    "receiver_get_err",
    "webhook_status_404",
    "webhook_transport_redacted",
    "joined_safe"
}
SecretTokens == {"raw_url_static", "raw_url_h1", "raw_url_h2"}
DiagTokens == SafeDiagTokens \cup SecretTokens

AllowedGetPaths(c) ==
    IF startK8sPath[c] = k8sPath THEN {k8sPath} ELSE {"h1", "h2"}

JoinDiagToken(pTok, sTok) ==
    IF pTok \in SecretTokens THEN pTok
    ELSE IF sTok \in SecretTokens THEN sTok
    ELSE "joined_safe"

Init ==
    /\ webhookMode \in WebhookModes
    /\ hasPrimary \in (IF webhookMode = "dynamic" THEN {TRUE} ELSE BOOLEAN)
    /\ k8sPath = "h1"
    /\ cachedPath = "empty"
    /\ cacheGen = 0
    /\ everCachedH2 = FALSE
    /\ phase = [c \in Callers |-> "Idle"]
    /\ commitKind = [c \in Callers |-> "none"]
    /\ priOutcome = [c \in Callers |-> "None"]
    /\ secAttempted = [c \in Callers |-> FALSE]
    /\ secOutcome = [c \in Callers |-> "None"]
    /\ obsGen = [c \in Callers |-> 0]
    /\ startK8sPath = [c \in Callers |-> "none"]
    /\ usedPath = [c \in Callers |-> "none"]
    /\ usedGen = [c \in Callers |-> 0]
    /\ patchCount = [c \in Callers |-> 0]
    /\ getCount = [c \in Callers |-> 0]
    /\ postCount = [c \in Callers |-> 0]
    /\ post404Count = [c \in Callers |-> 0]
    /\ refreshCount = [c \in Callers |-> 0]
    /\ lastPriErr = [c \in Callers |-> "none"]
    /\ lastSecErr = [c \in Callers |-> "none"]
    /\ warning = [c \in Callers |-> "none"]
    /\ warnToken = [c \in Callers |-> "none"]
    /\ result = [c \in Callers |-> "none"]
    /\ errToken = [c \in Callers |-> "none"]

StartCoreOnlySkip(c) ==
    /\ phase[c] = "Idle"
    /\ commitKind' = [commitKind EXCEPT ![c] = "core_only"]
    /\ phase' = [phase EXCEPT ![c] = "Done"]
    /\ result' = [result EXCEPT ![c] = "ok"]
    /\ errToken' = [errToken EXCEPT ![c] = "none"]
    /\ warning' = [warning EXCEPT ![c] = "none"]
    /\ warnToken' = [warnToken EXCEPT ![c] = "none"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, priOutcome, secAttempted, secOutcome, obsGen, startK8sPath, usedPath, usedGen, patchCount, getCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr>>

StartTenantNotify(c) ==
    /\ phase[c] = "Idle"
    /\ commitKind' = [commitKind EXCEPT ![c] = "tenant"]
    /\ IF hasPrimary
       THEN /\ phase' = [phase EXCEPT ![c] = "Primary"]
            /\ UNCHANGED priOutcome
       ELSE /\ phase' = [phase EXCEPT ![c] = "SecondaryReady"]
            /\ priOutcome' = [priOutcome EXCEPT ![c] = "Skipped"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, secAttempted, secOutcome, obsGen, startK8sPath, usedPath, usedGen, patchCount, getCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

PrimaryPatchOK(c) ==
    /\ phase[c] = "Primary"
    /\ hasPrimary
    /\ priOutcome' = [priOutcome EXCEPT ![c] = "OK"]
    /\ patchCount' = [patchCount EXCEPT ![c] = 2]
    /\ lastPriErr' = [lastPriErr EXCEPT ![c] = "none"]
    /\ phase' = [phase EXCEPT ![c] = "SecondaryReady"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, secAttempted, secOutcome, obsGen, startK8sPath, usedPath, usedGen, getCount, postCount, post404Count, refreshCount, lastSecErr, warning, warnToken, result, errToken>>

PrimaryPatchFail(c, patches) ==
    /\ phase[c] = "Primary"
    /\ hasPrimary
    /\ patches \in {1, 2}
    /\ priOutcome' = [priOutcome EXCEPT ![c] = "Fail"]
    /\ patchCount' = [patchCount EXCEPT ![c] = patches]
    /\ lastPriErr' = [lastPriErr EXCEPT ![c] = "patch_err"]
    /\ phase' = [phase EXCEPT ![c] = "SecondaryReady"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, secAttempted, secOutcome, obsGen, startK8sPath, usedPath, usedGen, getCount, postCount, post404Count, refreshCount, lastSecErr, warning, warnToken, result, errToken>>

PrimaryPatchSubTimeout(c, patches) ==
    /\ phase[c] = "Primary"
    /\ hasPrimary
    /\ patches \in {1, 2}
    /\ priOutcome' = [priOutcome EXCEPT ![c] = "SubTimeout"]
    /\ patchCount' = [patchCount EXCEPT ![c] = patches]
    /\ lastPriErr' = [lastPriErr EXCEPT ![c] = "patch_timeout"]
    /\ phase' = [phase EXCEPT ![c] = "SecondaryReady"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, secAttempted, secOutcome, obsGen, startK8sPath, usedPath, usedGen, getCount, postCount, post404Count, refreshCount, lastSecErr, warning, warnToken, result, errToken>>

BeginStaticPost(c) ==
    /\ phase[c] = "SecondaryReady"
    /\ webhookMode = "static"
    /\ secAttempted' = [secAttempted EXCEPT ![c] = TRUE]
    /\ usedPath' = [usedPath EXCEPT ![c] = "static"]
    /\ phase' = [phase EXCEPT ![c] = "Posting"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secOutcome, obsGen, startK8sPath, usedGen, patchCount, getCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

ResolveCacheHit(c) ==
    /\ phase[c] = "SecondaryReady"
    /\ webhookMode = "dynamic"
    /\ cachedPath # "empty"
    /\ secAttempted' = [secAttempted EXCEPT ![c] = TRUE]
    /\ usedPath' = [usedPath EXCEPT ![c] = cachedPath]
    /\ usedGen' = [usedGen EXCEPT ![c] = cacheGen]
    /\ phase' = [phase EXCEPT ![c] = "Posting"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secOutcome, obsGen, startK8sPath, patchCount, getCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

BeginGet(c) ==
    /\ phase[c] = "SecondaryReady"
    /\ webhookMode = "dynamic"
    /\ cachedPath = "empty"
    /\ secAttempted' = [secAttempted EXCEPT ![c] = TRUE]
    /\ obsGen' = [obsGen EXCEPT ![c] = cacheGen]
    /\ startK8sPath' = [startK8sPath EXCEPT ![c] = k8sPath]
    /\ phase' = [phase EXCEPT ![c] = "GetInFlight"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secOutcome, usedPath, usedGen, patchCount, getCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

RotateReceiver ==
    /\ webhookMode = "dynamic"
    /\ k8sPath = "h1"
    /\ k8sPath' = "h2"
    /\ UNCHANGED <<webhookMode, hasPrimary, cachedPath, cacheGen, everCachedH2, phase, commitKind, priOutcome, secAttempted, secOutcome, obsGen, startK8sPath, usedPath, usedGen, patchCount, getCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

CompleteGetStore(c, p) ==
    /\ phase[c] = "GetInFlight"
    /\ webhookMode = "dynamic"
    /\ p \in AllowedGetPaths(c)
    /\ cacheGen = obsGen[c]
    /\ getCount' = [getCount EXCEPT ![c] = @ + 1]
    /\ cachedPath' = p
    /\ cacheGen' = cacheGen + 1
    /\ everCachedH2' = (everCachedH2 \/ (p = "h2"))
    /\ usedPath' = [usedPath EXCEPT ![c] = p]
    /\ usedGen' = [usedGen EXCEPT ![c] = cacheGen + 1]
    /\ phase' = [phase EXCEPT ![c] = "Posting"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, commitKind, priOutcome, secAttempted, secOutcome, obsGen, startK8sPath, patchCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

CompleteGetStale(c, p) ==
    /\ phase[c] = "GetInFlight"
    /\ webhookMode = "dynamic"
    /\ p \in AllowedGetPaths(c)
    /\ cacheGen # obsGen[c]
    /\ getCount' = [getCount EXCEPT ![c] = @ + 1]
    /\ usedPath' = [usedPath EXCEPT ![c] = p]
    /\ usedGen' = [usedGen EXCEPT ![c] = obsGen[c]]
    /\ phase' = [phase EXCEPT ![c] = "Posting"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secAttempted, secOutcome, obsGen, startK8sPath, patchCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

FailGet(c) ==
    /\ phase[c] = "GetInFlight"
    /\ webhookMode = "dynamic"
    /\ getCount' = [getCount EXCEPT ![c] = @ + 1]
    /\ secOutcome' = [secOutcome EXCEPT ![c] = "Fail"]
    /\ lastSecErr' = [lastSecErr EXCEPT ![c] = "receiver_get_err"]
    /\ phase' = [phase EXCEPT ![c] = "Finalizing"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secAttempted, obsGen, startK8sPath, usedPath, usedGen, patchCount, postCount, post404Count, refreshCount, lastPriErr, warning, warnToken, result, errToken>>

WebhookPostOK(c) ==
    /\ phase[c] = "Posting"
    /\ postCount[c] < 2
    /\ postCount' = [postCount EXCEPT ![c] = @ + 1]
    /\ secOutcome' = [secOutcome EXCEPT ![c] = "OK"]
    /\ lastSecErr' = [lastSecErr EXCEPT ![c] = "none"]
    /\ phase' = [phase EXCEPT ![c] = "Finalizing"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secAttempted, obsGen, startK8sPath, usedPath, usedGen, patchCount, getCount, post404Count, refreshCount, lastPriErr, warning, warnToken, result, errToken>>

WebhookPost404First(c) ==
    /\ phase[c] = "Posting"
    /\ webhookMode = "dynamic"
    /\ postCount[c] = 0
    /\ refreshCount[c] = 0
    /\ postCount' = [postCount EXCEPT ![c] = 1]
    /\ post404Count' = [post404Count EXCEPT ![c] = 1]
    /\ lastSecErr' = [lastSecErr EXCEPT ![c] = "webhook_status_404"]
    /\ phase' = [phase EXCEPT ![c] = "NeedRefresh404"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secAttempted, secOutcome, obsGen, startK8sPath, usedPath, usedGen, patchCount, getCount, refreshCount, lastPriErr, warning, warnToken, result, errToken>>

WebhookPost404Terminal(c) ==
    /\ phase[c] = "Posting"
    /\ \/ (webhookMode = "dynamic" /\ postCount[c] = 1 /\ refreshCount[c] = 1)
       \/ (webhookMode = "static" /\ postCount[c] = 0)
    /\ postCount' = [postCount EXCEPT ![c] = @ + 1]
    /\ post404Count' = [post404Count EXCEPT ![c] = @ + 1]
    /\ secOutcome' = [secOutcome EXCEPT ![c] = "Fail"]
    /\ lastSecErr' = [lastSecErr EXCEPT ![c] = "webhook_status_404"]
    /\ phase' = [phase EXCEPT ![c] = "Finalizing"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secAttempted, obsGen, startK8sPath, usedPath, usedGen, patchCount, getCount, refreshCount, lastPriErr, warning, warnToken, result, errToken>>

WebhookPostErr(c) ==
    /\ phase[c] = "Posting"
    /\ postCount[c] < 2
    /\ postCount' = [postCount EXCEPT ![c] = @ + 1]
    /\ secOutcome' = [secOutcome EXCEPT ![c] = "Fail"]
    /\ lastSecErr' = [lastSecErr EXCEPT ![c] = "webhook_transport_redacted"]
    /\ phase' = [phase EXCEPT ![c] = "Finalizing"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secAttempted, obsGen, startK8sPath, usedPath, usedGen, patchCount, getCount, post404Count, refreshCount, lastPriErr, warning, warnToken, result, errToken>>

RefreshReuseCache(c) ==
    /\ phase[c] = "NeedRefresh404"
    /\ webhookMode = "dynamic"
    /\ refreshCount[c] = 0
    /\ cacheGen > usedGen[c]
    /\ cachedPath # "empty"
    /\ cachedPath # usedPath[c]
    /\ refreshCount' = [refreshCount EXCEPT ![c] = 1]
    /\ usedPath' = [usedPath EXCEPT ![c] = cachedPath]
    /\ usedGen' = [usedGen EXCEPT ![c] = cacheGen]
    /\ phase' = [phase EXCEPT ![c] = "Posting"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secAttempted, secOutcome, obsGen, startK8sPath, patchCount, getCount, postCount, post404Count, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

BeginRefreshInvalidateGet(c) ==
    /\ phase[c] = "NeedRefresh404"
    /\ webhookMode = "dynamic"
    /\ refreshCount[c] = 0
    /\ cachedPath # "empty"
    /\ (cacheGen = usedGen[c] \/ cachedPath = usedPath[c])
    /\ cachedPath' = "empty"
    /\ cacheGen' = cacheGen + 1
    /\ refreshCount' = [refreshCount EXCEPT ![c] = 1]
    /\ obsGen' = [obsGen EXCEPT ![c] = cacheGen + 1]
    /\ startK8sPath' = [startK8sPath EXCEPT ![c] = k8sPath]
    /\ phase' = [phase EXCEPT ![c] = "GetInFlight"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, everCachedH2, commitKind, priOutcome, secAttempted, secOutcome, usedPath, usedGen, patchCount, getCount, postCount, post404Count, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

BeginRefreshJoinEmptyGet(c) ==
    /\ phase[c] = "NeedRefresh404"
    /\ webhookMode = "dynamic"
    /\ refreshCount[c] = 0
    /\ cachedPath = "empty"
    /\ refreshCount' = [refreshCount EXCEPT ![c] = 1]
    /\ obsGen' = [obsGen EXCEPT ![c] = cacheGen]
    /\ startK8sPath' = [startK8sPath EXCEPT ![c] = k8sPath]
    /\ phase' = [phase EXCEPT ![c] = "GetInFlight"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secAttempted, secOutcome, usedPath, usedGen, patchCount, getCount, postCount, post404Count, lastPriErr, lastSecErr, warning, warnToken, result, errToken>>

FinishNotify(c) ==
    /\ phase[c] = "Finalizing"
    /\ secOutcome[c] \in {"OK", "Fail"}
    /\ phase' = [phase EXCEPT ![c] = "Done"]
    /\ IF priOutcome[c] = "OK"
       THEN /\ result' = [result EXCEPT ![c] = "ok"]
            /\ errToken' = [errToken EXCEPT ![c] = "none"]
            /\ IF secOutcome[c] = "Fail"
               THEN /\ warning' = [warning EXCEPT ![c] = "secondary_warn"]
                    /\ warnToken' = [warnToken EXCEPT ![c] = lastSecErr[c]]
               ELSE /\ warning' = [warning EXCEPT ![c] = "none"]
                    /\ warnToken' = [warnToken EXCEPT ![c] = "none"]
       ELSE IF priOutcome[c] \in {"Fail", "SubTimeout"}
            THEN IF secOutcome[c] = "OK"
                 THEN /\ result' = [result EXCEPT ![c] = "ok"]
                      /\ errToken' = [errToken EXCEPT ![c] = "none"]
                      /\ warning' = [warning EXCEPT ![c] = "primary_warn"]
                      /\ warnToken' = [warnToken EXCEPT ![c] = lastPriErr[c]]
                 ELSE /\ result' = [result EXCEPT ![c] = "err_joined"]
                      /\ errToken' = [errToken EXCEPT ![c] = JoinDiagToken(lastPriErr[c], lastSecErr[c])]
                      /\ warning' = [warning EXCEPT ![c] = "none"]
                      /\ warnToken' = [warnToken EXCEPT ![c] = "none"]
            ELSE IF secOutcome[c] = "OK"
                 THEN /\ result' = [result EXCEPT ![c] = "ok"]
                      /\ errToken' = [errToken EXCEPT ![c] = "none"]
                      /\ warning' = [warning EXCEPT ![c] = "none"]
                      /\ warnToken' = [warnToken EXCEPT ![c] = "none"]
                 ELSE /\ result' = [result EXCEPT ![c] = "err_secondary"]
                      /\ errToken' = [errToken EXCEPT ![c] = lastSecErr[c]]
                      /\ warning' = [warning EXCEPT ![c] = "none"]
                      /\ warnToken' = [warnToken EXCEPT ![c] = "none"]
    /\ UNCHANGED <<webhookMode, hasPrimary, k8sPath, cachedPath, cacheGen, everCachedH2, commitKind, priOutcome, secAttempted, secOutcome, obsGen, startK8sPath, usedPath, usedGen, patchCount, getCount, postCount, post404Count, refreshCount, lastPriErr, lastSecErr>>

TerminalStutter ==
    /\ \A c \in Callers : phase[c] = "Done"
    /\ UNCHANGED vars

Next ==
    \/ RotateReceiver
    \/ TerminalStutter
    \/ \E c \in Callers :
        \/ StartCoreOnlySkip(c)
        \/ StartTenantNotify(c)
        \/ PrimaryPatchOK(c)
        \/ (\E patches \in {1, 2} : PrimaryPatchFail(c, patches))
        \/ (\E patches \in {1, 2} : PrimaryPatchSubTimeout(c, patches))
        \/ BeginStaticPost(c)
        \/ ResolveCacheHit(c)
        \/ BeginGet(c)
        \/ (\E p \in ReceiverPaths : CompleteGetStore(c, p))
        \/ (\E p \in ReceiverPaths : CompleteGetStale(c, p))
        \/ FailGet(c)
        \/ WebhookPostOK(c)
        \/ WebhookPost404First(c)
        \/ WebhookPost404Terminal(c)
        \/ WebhookPostErr(c)
        \/ RefreshReuseCache(c)
        \/ BeginRefreshInvalidateGet(c)
        \/ BeginRefreshJoinEmptyGet(c)
        \/ FinishNotify(c)

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ webhookMode \in WebhookModes
    /\ hasPrimary \in BOOLEAN
    /\ k8sPath \in ReceiverPaths
    /\ cachedPath \in CacheValues
    /\ cacheGen \in 0..MaxCacheGen
    /\ everCachedH2 \in BOOLEAN
    /\ phase \in [Callers -> Phases]
    /\ commitKind \in [Callers -> CommitKinds]
    /\ priOutcome \in [Callers -> PriOutcomes]
    /\ secAttempted \in [Callers -> BOOLEAN]
    /\ secOutcome \in [Callers -> SecOutcomes]
    /\ obsGen \in [Callers -> 0..MaxCacheGen]
    /\ startK8sPath \in [Callers -> {"none", "h1", "h2"}]
    /\ usedPath \in [Callers -> UsedPaths]
    /\ usedGen \in [Callers -> 0..MaxCacheGen]
    /\ patchCount \in [Callers -> 0..2]
    /\ getCount \in [Callers -> 0..2]
    /\ postCount \in [Callers -> 0..2]
    /\ post404Count \in [Callers -> 0..2]
    /\ refreshCount \in [Callers -> 0..1]
    /\ lastPriErr \in [Callers -> DiagTokens]
    /\ lastSecErr \in [Callers -> DiagTokens]
    /\ warning \in [Callers -> Warnings]
    /\ warnToken \in [Callers -> DiagTokens]
    /\ result \in [Callers -> Results]
    /\ errToken \in [Callers -> DiagTokens]

NoStaleCacheOverwrite ==
    everCachedH2 => cachedPath # "h1"

CacheCoherence ==
    /\ (cachedPath = "h2") => everCachedH2
    /\ (cachedPath # "empty") => (cacheGen >= 1 /\ webhookMode = "dynamic")
    /\ (webhookMode = "static") => (cachedPath = "empty" /\ cacheGen = 0 /\ k8sPath = "h1")
    /\ \A c \in Callers : obsGen[c] <= cacheGen /\ usedGen[c] <= cacheGen

AtMostOneRetryPerNotify ==
    \A c \in Callers :
        /\ postCount[c] <= 2
        /\ post404Count[c] <= 2
        /\ refreshCount[c] <= 1
        /\ getCount[c] <= 2
        /\ (webhookMode = "static") => (postCount[c] <= 1 /\ refreshCount[c] = 0 /\ getCount[c] = 0)

RetryOnlyOnDynamic404 ==
    \A c \in Callers :
        (postCount[c] = 2 \/ refreshCount[c] = 1 \/ phase[c] = "NeedRefresh404")
            => (webhookMode = "dynamic" /\ post404Count[c] >= 1)

Double404FailsWithoutLoop ==
    \A c \in Callers :
        (post404Count[c] = 2) =>
            /\ postCount[c] = 2
            /\ refreshCount[c] = 1
            /\ secOutcome[c] = "Fail"
            /\ lastSecErr[c] = "webhook_status_404"
            /\ phase[c] \in {"Finalizing", "Done"}

CoreOnlyCommitZeroIO ==
    \A c \in Callers :
        (commitKind[c] = "core_only") =>
            /\ patchCount[c] = 0
            /\ getCount[c] = 0
            /\ postCount[c] = 0
            /\ post404Count[c] = 0
            /\ refreshCount[c] = 0
            /\ ~secAttempted[c]
            /\ priOutcome[c] = "None"
            /\ secOutcome[c] = "None"
            /\ warning[c] = "none"
            /\ warnToken[c] = "none"
            /\ result[c] = "ok"
            /\ errToken[c] = "none"

PrimarySubTimeoutPreservesSecondary ==
    \A c \in Callers :
        (priOutcome[c] = "SubTimeout" /\ phase[c] = "Done")
            => (secAttempted[c] /\ secOutcome[c] \in {"OK", "Fail"})

DualPathOutcomeContract ==
    \A c \in Callers :
        (phase[c] = "Done" /\ commitKind[c] = "tenant") =>
            /\ ((priOutcome[c] = "OK" /\ secOutcome[c] = "OK")
                => (result[c] = "ok" /\ errToken[c] = "none" /\ warning[c] = "none" /\ warnToken[c] = "none"))
            /\ ((priOutcome[c] = "OK" /\ secOutcome[c] = "Fail")
                => (result[c] = "ok" /\ errToken[c] = "none" /\ warning[c] = "secondary_warn" /\ warnToken[c] = lastSecErr[c]))
            /\ ((priOutcome[c] \in {"Fail", "SubTimeout"} /\ secOutcome[c] = "OK")
                => (result[c] = "ok" /\ errToken[c] = "none" /\ warning[c] = "primary_warn" /\ warnToken[c] = lastPriErr[c]))
            /\ ((priOutcome[c] \in {"Fail", "SubTimeout"} /\ secOutcome[c] = "Fail")
                => (result[c] = "err_joined" /\ errToken[c] = "joined_safe" /\ warning[c] = "none" /\ warnToken[c] = "none"))
            /\ ((priOutcome[c] = "Skipped" /\ secOutcome[c] = "OK")
                => (result[c] = "ok" /\ errToken[c] = "none" /\ warning[c] = "none" /\ warnToken[c] = "none"))
            /\ ((priOutcome[c] = "Skipped" /\ secOutcome[c] = "Fail")
                => (result[c] = "err_secondary" /\ errToken[c] = lastSecErr[c] /\ warning[c] = "none" /\ warnToken[c] = "none"))

RedactionContract ==
    \A c \in Callers :
        /\ lastPriErr[c] \notin SecretTokens
        /\ lastSecErr[c] \notin SecretTokens
        /\ errToken[c] \notin SecretTokens
        /\ warnToken[c] \notin SecretTokens
        /\ (result[c] = "ok" => errToken[c] = "none")
        /\ (warning[c] = "none" => warnToken[c] = "none")

====
