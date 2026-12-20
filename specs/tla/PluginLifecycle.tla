---- MODULE PluginLifecycle ----
EXTENDS Naturals, FiniteSets

CONSTANTS
    MaxRev,
    MaxSecretGen

VARIABLES
    cpOnline,
    leaseHolder,
    leaseOp,
    leasePlugin,
    preCommitLiveMutated,
    gitHeadRev,
    gitTreeAtRev,
    gitLastEnableRev,
    gitLastDeleteRev,
    gitSecretNonce,
    gitHasPlaintextSecret,
    rpcExposedSecretValue,
    k8sSecretGen,
    fluxGitRev,
    ksAppliedRev,
    ksReconciling,
    liveHelmState,
    orphanCleanedWhileInvalid,
    pluginCacheStatus,
    legacyJevReady,
    everHarnessJevActive,
    jevActiveRoute

vars == <<
    cpOnline,
    leaseHolder,
    leaseOp,
    leasePlugin,
    preCommitLiveMutated,
    gitHeadRev,
    gitTreeAtRev,
    gitLastEnableRev,
    gitLastDeleteRev,
    gitSecretNonce,
    gitHasPlaintextSecret,
    rpcExposedSecretValue,
    k8sSecretGen,
    fluxGitRev,
    ksAppliedRev,
    ksReconciling,
    liveHelmState,
    orphanCleanedWhileInvalid,
    pluginCacheStatus,
    legacyJevReady,
    everHarnessJevActive,
    jevActiveRoute
>>

Plugins == {"ext-dns-dhcp", "ai-jev-mcp"}
Actors == {"op1", "op2"}
LeaseHolders == {"None", "op1", "op2"}
LeaseOps == {"None", "Enable", "Disable"}
LeasePlugins == {"None", "ext-dns-dhcp", "ai-jev-mcp"}
RevTags == {"r0", "r1", "r2", "r3", "r4"}

RevTag(r) ==
    CASE r = 0 -> "r0"
      [] r = 1 -> "r1"
      [] r = 2 -> "r2"
      [] r = 3 -> "r3"
      [] OTHER -> "r4"

HelmStates == {
    "Absent",
    "Installing",
    "Ready",
    "Degraded",
    "SuspendedOrphan",
    "Uninstalling"
}

CacheStatuses == {
    "Available",
    "Reconciling",
    "Active",
    "Degraded",
    "Disabled"
}

JevRoutes == {"Deterministic", "Legacy", "Harness"}

ComputePluginStatus(desiredInGit, helmSt, everDeleted) ==
    IF desiredInGit
    THEN CASE helmSt = "Ready" -> "Active"
           [] helmSt = "Degraded" -> "Degraded"
           [] OTHER -> "Reconciling"
    ELSE IF helmSt = "Absent"
         THEN IF everDeleted THEN "Disabled" ELSE "Available"
         ELSE "Reconciling"

ComputeJevRoute(desiredJev, helmJev, secGenJev, legReady) ==
    IF desiredJev /\ helmJev = "Ready" /\ secGenJev >= 1
    THEN "Harness"
    ELSE IF legReady
         THEN "Legacy"
         ELSE "Deterministic"

IsPathDeletedAndConverged(p, headRev, fGitRev, kAppRev, kRec, treeMap, lastEnMap, lastDelMap) ==
    /\ ~kRec
    /\ fGitRev > 0
    /\ kAppRev > 0
    /\ ~treeMap[RevTag(headRev)][p]
    /\ ~treeMap[RevTag(fGitRev)][p]
    /\ ~treeMap[RevTag(kAppRev)][p]
    /\ lastDelMap[p] > 0
    /\ lastDelMap[p] <= fGitRev
    /\ lastDelMap[p] <= kAppRev
    /\ lastEnMap[p] < lastDelMap[p]

Init ==
    /\ cpOnline = TRUE
    /\ leaseHolder = "None"
    /\ leaseOp = "None"
    /\ leasePlugin = "None"
    /\ preCommitLiveMutated = FALSE
    /\ gitHeadRev = 0
    /\ gitTreeAtRev = [rt \in RevTags |-> [p \in Plugins |-> FALSE]]
    /\ gitLastEnableRev = [p \in Plugins |-> 0]
    /\ gitLastDeleteRev = [p \in Plugins |-> 0]
    /\ gitSecretNonce = [p \in Plugins |-> 0]
    /\ gitHasPlaintextSecret = [p \in Plugins |-> FALSE]
    /\ rpcExposedSecretValue = FALSE
    /\ k8sSecretGen = [p \in Plugins |-> 0]
    /\ fluxGitRev = 0
    /\ ksAppliedRev = 0
    /\ ksReconciling = FALSE
    /\ liveHelmState = [p \in Plugins |-> "Absent"]
    /\ orphanCleanedWhileInvalid = FALSE
    /\ pluginCacheStatus = [p \in Plugins |-> "Available"]
    /\ legacyJevReady = TRUE
    /\ everHarnessJevActive = FALSE
    /\ jevActiveRoute = "Legacy"

\* 1. Write-only K8s Secret upsert / rotation in namespace ark-plugins
\* (auto-minted Bearer auth token or user secret_values; never writes plaintext to Git or RPC).
UpsertPluginSecret(p) ==
    /\ cpOnline = TRUE
    /\ k8sSecretGen[p] < MaxSecretGen
    /\ k8sSecretGen' = [k8sSecretGen EXCEPT ![p] = k8sSecretGen[p] + 1]
    /\ UNCHANGED <<
        cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
        gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
        gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
        fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,
        orphanCleanedWhileInvalid, pluginCacheStatus, legacyJevReady,
        everHarnessJevActive, jevActiveRoute
       >>

\* 2. Zero-secret-leak in-cluster adoption of legacy VM 2072 GEMINI_API_KEY into ark-plugins Secret.
AdoptLegacyJevSecret ==
    /\ cpOnline = TRUE
    /\ legacyJevReady = TRUE
    /\ k8sSecretGen["ai-jev-mcp"] = 0
    /\ k8sSecretGen' = [k8sSecretGen EXCEPT !["ai-jev-mcp"] = 1]
    /\ UNCHANGED <<
        cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
        gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
        gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
        fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,
        orphanCleanedWhileInvalid, pluginCacheStatus, legacyJevReady,
        everHarnessJevActive, jevActiveRoute
       >>

\* 3. Lease acquisition & commit for EnablePlugin / UpdatePluginConfig.
AcquireEnableLease(a, p) ==
    /\ cpOnline = TRUE
    /\ leaseHolder = "None"
    /\ gitHeadRev < MaxRev
    /\ k8sSecretGen[p] >= 1
    /\ (~gitTreeAtRev[RevTag(gitHeadRev)][p] \/ gitSecretNonce[p] < k8sSecretGen[p])
    /\ leaseHolder' = a
    /\ leaseOp' = "Enable"
    /\ leasePlugin' = p
    /\ UNCHANGED <<
        cpOnline, preCommitLiveMutated, gitHeadRev, gitTreeAtRev,
        gitLastEnableRev, gitLastDeleteRev, gitSecretNonce,
        gitHasPlaintextSecret, rpcExposedSecretValue, k8sSecretGen,
        fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,
        orphanCleanedWhileInvalid, pluginCacheStatus, legacyJevReady,
        everHarnessJevActive, jevActiveRoute
       >>

CommitEnableOrConfigure(a, p) ==
    /\ cpOnline = TRUE
    /\ leaseHolder = a
    /\ leaseOp = "Enable"
    /\ leasePlugin = p
    /\ gitHeadRev < MaxRev
    /\ k8sSecretGen[p] >= 1
    /\ LET nextRev == gitHeadRev + 1
           curTree == gitTreeAtRev[RevTag(gitHeadRev)]
           nextTree == [curTree EXCEPT ![p] = TRUE]
           nextStatus == ComputePluginStatus(TRUE, liveHelmState[p], gitLastDeleteRev[p] > 0)
           nextJevRoute == ComputeJevRoute(
                nextTree["ai-jev-mcp"],
                liveHelmState["ai-jev-mcp"],
                k8sSecretGen["ai-jev-mcp"],
                legacyJevReady
           )
       IN /\ gitHeadRev' = nextRev
          /\ gitTreeAtRev' = [gitTreeAtRev EXCEPT ![RevTag(nextRev)] = nextTree]
          /\ gitLastEnableRev' = [gitLastEnableRev EXCEPT ![p] = nextRev]
          /\ gitSecretNonce' = [gitSecretNonce EXCEPT ![p] = k8sSecretGen[p]]
          /\ pluginCacheStatus' = [pluginCacheStatus EXCEPT ![p] = nextStatus]
          /\ jevActiveRoute' = nextJevRoute
          /\ everHarnessJevActive' = (everHarnessJevActive \/ nextJevRoute = "Harness")
          /\ leaseHolder' = "None"
          /\ leaseOp' = "None"
          /\ leasePlugin' = "None"
          /\ UNCHANGED <<
              cpOnline, preCommitLiveMutated, gitLastDeleteRev,
              gitHasPlaintextSecret, rpcExposedSecretValue, k8sSecretGen,
              fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,
              orphanCleanedWhileInvalid, legacyJevReady
             >>

\* 4. Lease acquisition & commit for DisablePlugin (Phase 6 #83/#84 rule:
\* read-only preflight; NEVER mutate live HelmRelease pre-commit).
AcquireDisableLease(a, p) ==
    /\ cpOnline = TRUE
    /\ leaseHolder = "None"
    /\ gitHeadRev < MaxRev
    /\ gitTreeAtRev[RevTag(gitHeadRev)][p] = TRUE
    /\ leaseHolder' = a
    /\ leaseOp' = "Disable"
    /\ leasePlugin' = p
    /\ UNCHANGED <<
        cpOnline, preCommitLiveMutated, gitHeadRev, gitTreeAtRev,
        gitLastEnableRev, gitLastDeleteRev, gitSecretNonce,
        gitHasPlaintextSecret, rpcExposedSecretValue, k8sSecretGen,
        fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,
        orphanCleanedWhileInvalid, pluginCacheStatus, legacyJevReady,
        everHarnessJevActive, jevActiveRoute
       >>

CommitDisablePlugin(a, p) ==
    /\ cpOnline = TRUE
    /\ leaseHolder = a
    /\ leaseOp = "Disable"
    /\ leasePlugin = p
    /\ gitHeadRev < MaxRev
    /\ gitTreeAtRev[RevTag(gitHeadRev)][p] = TRUE
    /\ LET nextRev == gitHeadRev + 1
           curTree == gitTreeAtRev[RevTag(gitHeadRev)]
           nextTree == [curTree EXCEPT ![p] = FALSE]
           nextStatus == ComputePluginStatus(FALSE, liveHelmState[p], TRUE)
           nextJevRoute == ComputeJevRoute(
                nextTree["ai-jev-mcp"],
                liveHelmState["ai-jev-mcp"],
                k8sSecretGen["ai-jev-mcp"],
                legacyJevReady
           )
       IN /\ gitHeadRev' = nextRev
          /\ gitTreeAtRev' = [gitTreeAtRev EXCEPT ![RevTag(nextRev)] = nextTree]
          /\ gitLastDeleteRev' = [gitLastDeleteRev EXCEPT ![p] = nextRev]
          /\ pluginCacheStatus' = [pluginCacheStatus EXCEPT ![p] = nextStatus]
          /\ jevActiveRoute' = nextJevRoute
          /\ leaseHolder' = "None"
          /\ leaseOp' = "None"
          /\ leasePlugin' = "None"
          /\ UNCHANGED <<
              cpOnline, preCommitLiveMutated, gitLastEnableRev, gitSecretNonce,
              gitHasPlaintextSecret, rpcExposedSecretValue, k8sSecretGen,
              fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,
              orphanCleanedWhileInvalid, legacyJevReady, everHarnessJevActive
             >>

AbortLease(a) ==
    /\ cpOnline = TRUE
    /\ leaseHolder = a
    /\ leaseHolder' = "None"
    /\ leaseOp' = "None"
    /\ leasePlugin' = "None"
    /\ UNCHANGED <<
        cpOnline, preCommitLiveMutated, gitHeadRev, gitTreeAtRev,
        gitLastEnableRev, gitLastDeleteRev, gitSecretNonce,
        gitHasPlaintextSecret, rpcExposedSecretValue, k8sSecretGen,
        fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,
        orphanCleanedWhileInvalid, pluginCacheStatus, legacyJevReady,
        everHarnessJevActive, jevActiveRoute
       >>

\* 5. Flux GitRepository/ark-state-git fetch and Kustomization/ark-plugins reconciliation.
FluxFetchGit(targetRev) ==
    /\ targetRev > fluxGitRev
    /\ targetRev <= gitHeadRev
    /\ fluxGitRev' = targetRev
    /\ UNCHANGED <<
        cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
        gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
        gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
        k8sSecretGen, ksAppliedRev, ksReconciling, liveHelmState,
        orphanCleanedWhileInvalid, pluginCacheStatus, legacyJevReady,
        everHarnessJevActive, jevActiveRoute
       >>

FluxBeginReconcile ==
    /\ ~ksReconciling
    /\ ksAppliedRev < fluxGitRev
    /\ ksReconciling' = TRUE
    /\ UNCHANGED <<
        cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
        gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
        gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
        k8sSecretGen, fluxGitRev, ksAppliedRev, liveHelmState,
        orphanCleanedWhileInvalid, pluginCacheStatus, legacyJevReady,
        everHarnessJevActive, jevActiveRoute
       >>

NextHelmOnFluxApply(presentAtRev, curHelm, orphanMode) ==
    IF presentAtRev
    THEN IF curHelm = "Ready" THEN "Ready" ELSE "Installing"
    ELSE IF curHelm = "Absent"
         THEN "Absent"
         ELSE IF orphanMode THEN "SuspendedOrphan" ELSE "Uninstalling"

FluxFinishReconcile(orphanOnPrune) ==
    /\ ksReconciling = TRUE
    /\ LET appliedTree == gitTreeAtRev[RevTag(fluxGitRev)]
           headTree == gitTreeAtRev[RevTag(gitHeadRev)]
           nextHelm == [p \in Plugins |->
                NextHelmOnFluxApply(appliedTree[p], liveHelmState[p], orphanOnPrune)]
           nextCache == IF cpOnline
                        THEN [p \in Plugins |->
                                ComputePluginStatus(headTree[p], nextHelm[p], gitLastDeleteRev[p] > 0)]
                        ELSE pluginCacheStatus
           nextRoute == IF cpOnline
                        THEN ComputeJevRoute(
                                headTree["ai-jev-mcp"],
                                nextHelm["ai-jev-mcp"],
                                k8sSecretGen["ai-jev-mcp"],
                                legacyJevReady)
                        ELSE jevActiveRoute
       IN /\ ksAppliedRev' = fluxGitRev
          /\ ksReconciling' = FALSE
          /\ liveHelmState' = nextHelm
          /\ pluginCacheStatus' = nextCache
          /\ jevActiveRoute' = nextRoute
          /\ everHarnessJevActive' = (everHarnessJevActive \/ (cpOnline /\ nextRoute = "Harness"))
          /\ UNCHANGED <<
              cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
              gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
              gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
              k8sSecretGen, fluxGitRev, orphanCleanedWhileInvalid, legacyJevReady
             >>

\* 6. Flux helm-controller asynchronous chart install / failure / uninstall completion.
HelmInstallReady(p) ==
    /\ liveHelmState[p] = "Installing"
    /\ k8sSecretGen[p] >= 1
    /\ LET nextHelm == [liveHelmState EXCEPT ![p] = "Ready"]
           headTree == gitTreeAtRev[RevTag(gitHeadRev)]
           nextCache == IF cpOnline
                        THEN [pluginCacheStatus EXCEPT ![p] =
                                ComputePluginStatus(headTree[p], "Ready", gitLastDeleteRev[p] > 0)]
                        ELSE pluginCacheStatus
           nextRoute == IF cpOnline
                        THEN ComputeJevRoute(
                                headTree["ai-jev-mcp"],
                                nextHelm["ai-jev-mcp"],
                                k8sSecretGen["ai-jev-mcp"],
                                legacyJevReady)
                        ELSE jevActiveRoute
       IN /\ liveHelmState' = nextHelm
          /\ pluginCacheStatus' = nextCache
          /\ jevActiveRoute' = nextRoute
          /\ everHarnessJevActive' = (everHarnessJevActive \/ (cpOnline /\ nextRoute = "Harness"))
          /\ UNCHANGED <<
              cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
              gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
              gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
              k8sSecretGen, fluxGitRev, ksAppliedRev, ksReconciling,
              orphanCleanedWhileInvalid, legacyJevReady
             >>

HelmInstallDegraded(p) ==
    /\ liveHelmState[p] = "Installing"
    /\ LET nextHelm == [liveHelmState EXCEPT ![p] = "Degraded"]
           headTree == gitTreeAtRev[RevTag(gitHeadRev)]
           nextCache == IF cpOnline
                        THEN [pluginCacheStatus EXCEPT ![p] =
                                ComputePluginStatus(headTree[p], "Degraded", gitLastDeleteRev[p] > 0)]
                        ELSE pluginCacheStatus
       IN /\ liveHelmState' = nextHelm
          /\ pluginCacheStatus' = nextCache
          /\ UNCHANGED <<
              cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
              gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
              gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
              k8sSecretGen, fluxGitRev, ksAppliedRev, ksReconciling,
              orphanCleanedWhileInvalid, legacyJevReady, everHarnessJevActive,
              jevActiveRoute
             >>

HelmFinishUninstall(p) ==
    /\ liveHelmState[p] = "Uninstalling"
    /\ LET nextHelm == [liveHelmState EXCEPT ![p] = "Absent"]
           headTree == gitTreeAtRev[RevTag(gitHeadRev)]
           nextCache == IF cpOnline
                        THEN [pluginCacheStatus EXCEPT ![p] =
                                ComputePluginStatus(headTree[p], "Absent", gitLastDeleteRev[p] > 0)]
                        ELSE pluginCacheStatus
           nextRoute == IF cpOnline
                        THEN ComputeJevRoute(
                                headTree["ai-jev-mcp"],
                                nextHelm["ai-jev-mcp"],
                                k8sSecretGen["ai-jev-mcp"],
                                legacyJevReady)
                        ELSE jevActiveRoute
       IN /\ liveHelmState' = nextHelm
          /\ pluginCacheStatus' = nextCache
          /\ jevActiveRoute' = nextRoute
          /\ UNCHANGED <<
              cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
              gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
              gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
              k8sSecretGen, fluxGitRev, ksAppliedRev, ksReconciling,
              orphanCleanedWhileInvalid, legacyJevReady, everHarnessJevActive
             >>

\* 7. Flux-converged orphan HelmRelease uninstall under Lease (#83/#84 pattern).
\* Strictly requires Lease + IsPathDeletedAndConverged so a rapid disable -> re-enable
\* race or unconverged Kustomization NEVER deletes an active/re-enabled HelmRelease.
CleanupOrphanedHelmRelease(p) ==
    /\ cpOnline = TRUE
    /\ leaseHolder = "None"
    /\ liveHelmState[p] \in {"SuspendedOrphan", "Ready", "Degraded"}
    /\ IsPathDeletedAndConverged(
        p, gitHeadRev, fluxGitRev, ksAppliedRev, ksReconciling,
        gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev)
    /\ LET invalidCleanup ==
            \/ gitTreeAtRev[RevTag(gitHeadRev)][p]
            \/ ksReconciling
            \/ ksAppliedRev < gitLastDeleteRev[p]
            \/ gitLastEnableRev[p] >= gitLastDeleteRev[p]
           nextHelm == [liveHelmState EXCEPT ![p] = "Uninstalling"]
           headTree == gitTreeAtRev[RevTag(gitHeadRev)]
           nextCache == [pluginCacheStatus EXCEPT ![p] =
                            ComputePluginStatus(headTree[p], "Uninstalling", gitLastDeleteRev[p] > 0)]
           nextRoute == ComputeJevRoute(
                            headTree["ai-jev-mcp"],
                            nextHelm["ai-jev-mcp"],
                            k8sSecretGen["ai-jev-mcp"],
                            legacyJevReady)
       IN /\ orphanCleanedWhileInvalid' = (orphanCleanedWhileInvalid \/ invalidCleanup)
          /\ liveHelmState' = nextHelm
          /\ pluginCacheStatus' = nextCache
          /\ jevActiveRoute' = nextRoute
          /\ UNCHANGED <<
              cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
              gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
              gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
              k8sSecretGen, fluxGitRev, ksAppliedRev, ksReconciling,
              legacyJevReady, everHarnessJevActive
             >>

\* 8. Safe retirement of legacy manual ark-system/ai-jev-mcp only AFTER
\* harness-managed ark-plugins/ai-jev-mcp is ACTIVE and routing via Harness.
RetireLegacyJev ==
    /\ cpOnline = TRUE
    /\ legacyJevReady = TRUE
    /\ gitTreeAtRev[RevTag(gitHeadRev)]["ai-jev-mcp"] = TRUE
    /\ liveHelmState["ai-jev-mcp"] = "Ready"
    /\ k8sSecretGen["ai-jev-mcp"] >= 1
    /\ jevActiveRoute = "Harness"
    /\ legacyJevReady' = FALSE
    /\ UNCHANGED <<
        cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
        gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
        gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
        k8sSecretGen, fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,
        orphanCleanedWhileInvalid, pluginCacheStatus, everHarnessJevActive,
        jevActiveRoute
       >>

\* 9. Control-plane crash and restart recovery (rehydrates desired state from state.git
\* and runtime state from ClusterSyncer HelmRelease/Pod informers + ark-plugins Secrets).
CrashControlPlane ==
    /\ cpOnline = TRUE
    /\ cpOnline' = FALSE
    /\ leaseHolder' = "None"
    /\ leaseOp' = "None"
    /\ leasePlugin' = "None"
    /\ pluginCacheStatus' = [p \in Plugins |-> "Available"]
    /\ UNCHANGED <<
        preCommitLiveMutated, gitHeadRev, gitTreeAtRev, gitLastEnableRev,
        gitLastDeleteRev, gitSecretNonce, gitHasPlaintextSecret,
        rpcExposedSecretValue, k8sSecretGen, fluxGitRev, ksAppliedRev,
        ksReconciling, liveHelmState, orphanCleanedWhileInvalid,
        legacyJevReady, everHarnessJevActive, jevActiveRoute
       >>

RecoverControlPlane ==
    /\ cpOnline = FALSE
    /\ LET headTree == gitTreeAtRev[RevTag(gitHeadRev)]
           rehydratedCache == [p \in Plugins |->
                ComputePluginStatus(headTree[p], liveHelmState[p], gitLastDeleteRev[p] > 0)]
           rehydratedRoute == ComputeJevRoute(
                headTree["ai-jev-mcp"],
                liveHelmState["ai-jev-mcp"],
                k8sSecretGen["ai-jev-mcp"],
                legacyJevReady)
       IN /\ cpOnline' = TRUE
          /\ pluginCacheStatus' = rehydratedCache
          /\ jevActiveRoute' = rehydratedRoute
          /\ everHarnessJevActive' = (everHarnessJevActive \/ rehydratedRoute = "Harness")
          /\ UNCHANGED <<
              leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,
              gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,
              gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,
              k8sSecretGen, fluxGitRev, ksAppliedRev, ksReconciling,
              liveHelmState, orphanCleanedWhileInvalid, legacyJevReady
             >>

Next ==
    \/ \E p \in Plugins : UpsertPluginSecret(p)
    \/ AdoptLegacyJevSecret
    \/ \E a \in Actors, p \in Plugins : AcquireEnableLease(a, p)
    \/ \E a \in Actors, p \in Plugins : CommitEnableOrConfigure(a, p)
    \/ \E a \in Actors, p \in Plugins : AcquireDisableLease(a, p)
    \/ \E a \in Actors, p \in Plugins : CommitDisablePlugin(a, p)
    \/ \E a \in Actors : AbortLease(a)
    \/ \E r \in 1..MaxRev : FluxFetchGit(r)
    \/ FluxBeginReconcile
    \/ \E orphanMode \in BOOLEAN : FluxFinishReconcile(orphanMode)
    \/ \E p \in Plugins : HelmInstallReady(p)
    \/ \E p \in Plugins : HelmInstallDegraded(p)
    \/ \E p \in Plugins : HelmFinishUninstall(p)
    \/ \E p \in Plugins : CleanupOrphanedHelmRelease(p)
    \/ RetireLegacyJev
    \/ CrashControlPlane
    \/ RecoverControlPlane

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ cpOnline \in BOOLEAN
    /\ leaseHolder \in LeaseHolders
    /\ leaseOp \in LeaseOps
    /\ leasePlugin \in LeasePlugins
    /\ preCommitLiveMutated \in BOOLEAN
    /\ gitHeadRev \in 0..MaxRev
    /\ gitTreeAtRev \in [RevTags -> [Plugins -> BOOLEAN]]
    /\ gitLastEnableRev \in [Plugins -> 0..MaxRev]
    /\ gitLastDeleteRev \in [Plugins -> 0..MaxRev]
    /\ gitSecretNonce \in [Plugins -> 0..MaxSecretGen]
    /\ gitHasPlaintextSecret \in [Plugins -> BOOLEAN]
    /\ rpcExposedSecretValue \in BOOLEAN
    /\ k8sSecretGen \in [Plugins -> 0..MaxSecretGen]
    /\ fluxGitRev \in 0..MaxRev
    /\ ksAppliedRev \in 0..MaxRev
    /\ ksReconciling \in BOOLEAN
    /\ liveHelmState \in [Plugins -> HelmStates]
    /\ orphanCleanedWhileInvalid \in BOOLEAN
    /\ pluginCacheStatus \in [Plugins -> CacheStatuses]
    /\ legacyJevReady \in BOOLEAN
    /\ everHarnessJevActive \in BOOLEAN
    /\ jevActiveRoute \in JevRoutes

SingleWriterLeaseSafety ==
    /\ (~cpOnline => (leaseHolder = "None" /\ leaseOp = "None" /\ leasePlugin = "None"))
    /\ (leaseHolder = "None" <=> (leaseOp = "None" /\ leasePlugin = "None"))

NeverPreCommitLiveHelmMutation ==
    /\ preCommitLiveMutated = FALSE
    /\ \A p \in Plugins :
        (gitTreeAtRev[RevTag(gitHeadRev)][p] = TRUE
         /\ ksAppliedRev > 0
         /\ gitTreeAtRev[RevTag(ksAppliedRev)][p] = TRUE
         /\ (~ksReconciling \/ gitTreeAtRev[RevTag(fluxGitRev)][p] = TRUE))
        => liveHelmState[p] /= "Uninstalling"

OrphanUninstallRequiresFluxConvergence ==
    orphanCleanedWhileInvalid = FALSE

ZeroPlaintextSecretsInGitAndRpc ==
    /\ (\A p \in Plugins : gitHasPlaintextSecret[p] = FALSE)
    /\ rpcExposedSecretValue = FALSE

EnabledPluginRequiresConfiguredSecret ==
    \A p \in Plugins :
        gitTreeAtRev[RevTag(gitHeadRev)][p] = TRUE =>
            (k8sSecretGen[p] >= 1 /\ gitSecretNonce[p] >= 1 /\ gitSecretNonce[p] <= k8sSecretGen[p])

ActiveStatusRequiresReadyHelmAndGitDesired ==
    \A p \in Plugins :
        (cpOnline /\ pluginCacheStatus[p] = "Active") =>
            (gitTreeAtRev[RevTag(gitHeadRev)][p] = TRUE /\ liveHelmState[p] = "Ready")

DisabledStatusRequiresAbsentHelmAndGitDeleted ==
    \A p \in Plugins :
        (cpOnline /\ pluginCacheStatus[p] = "Disabled") =>
            (gitTreeAtRev[RevTag(gitHeadRev)][p] = FALSE /\ liveHelmState[p] = "Absent" /\ gitLastDeleteRev[p] > 0)

JevRouteConsistency ==
    /\ (cpOnline =>
            jevActiveRoute = ComputeJevRoute(
                gitTreeAtRev[RevTag(gitHeadRev)]["ai-jev-mcp"],
                liveHelmState["ai-jev-mcp"],
                k8sSecretGen["ai-jev-mcp"],
                legacyJevReady))
    /\ ((cpOnline /\ jevActiveRoute = "Harness") =>
            (gitTreeAtRev[RevTag(gitHeadRev)]["ai-jev-mcp"] = TRUE
             /\ liveHelmState["ai-jev-mcp"] = "Ready"
             /\ k8sSecretGen["ai-jev-mcp"] >= 1))

LegacyJevNeverRetiredBeforeHarnessActive ==
    ~legacyJevReady => everHarnessJevActive = TRUE

FluxRevisionMonotonicity ==
    /\ ksAppliedRev <= fluxGitRev
    /\ fluxGitRev <= gitHeadRev

====
