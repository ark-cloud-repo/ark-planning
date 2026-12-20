import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const PLUGINS = ["ext-dns-dhcp", "ai-jev-mcp"];
const REV_TAGS = ["r0", "r1", "r2", "r3", "r4"];

function revTag(r) {
  return `r${r}`;
}

function computePluginStatus(desiredInGit, helmSt, everDeleted) {
  if (desiredInGit) {
    if (helmSt === "Ready") return "Active";
    if (helmSt === "Degraded") return "Degraded";
    return "Reconciling";
  }
  if (helmSt === "Absent") {
    return everDeleted ? "Disabled" : "Available";
  }
  return "Reconciling";
}

function computeJevRoute(desiredJev, helmJev, secGenJev, legReady) {
  if (desiredJev && helmJev === "Ready" && secGenJev >= 1) return "Harness";
  if (legReady) return "Legacy";
  return "Deterministic";
}

function cloneState(s) {
  return JSON.parse(JSON.stringify(s));
}

function initialState() {
  const gitTreeAtRev = {};
  for (const rt of REV_TAGS) {
    gitTreeAtRev[rt] = { "ai-jev-mcp": false, "ext-dns-dhcp": false };
  }
  return {
    cpOnline: true,
    everHarnessJevActive: false,
    fluxGitRev: 0,
    gitHasPlaintextSecret: { "ai-jev-mcp": false, "ext-dns-dhcp": false },
    gitHeadRev: 0,
    gitLastDeleteRev: { "ai-jev-mcp": 0, "ext-dns-dhcp": 0 },
    gitLastEnableRev: { "ai-jev-mcp": 0, "ext-dns-dhcp": 0 },
    gitSecretNonce: { "ai-jev-mcp": 0, "ext-dns-dhcp": 0 },
    gitTreeAtRev,
    jevActiveRoute: "Legacy",
    k8sSecretGen: { "ai-jev-mcp": 0, "ext-dns-dhcp": 0 },
    ksAppliedRev: 0,
    ksReconciling: false,
    leaseHolder: "None",
    leaseOp: "None",
    leasePlugin: "None",
    legacyJevReady: true,
    liveHelmState: { "ai-jev-mcp": "Absent", "ext-dns-dhcp": "Absent" },
    orphanCleanedWhileInvalid: false,
    pluginCacheStatus: { "ai-jev-mcp": "Available", "ext-dns-dhcp": "Available" },
    preCommitLiveMutated: false,
    rpcExposedSecretValue: false,
  };
}

function applyStep(prev, action, params = []) {
  const s = cloneState(prev);
  switch (action) {
    case "UpsertPluginSecret": {
      const [p] = params;
      s.k8sSecretGen[p] += 1;
      break;
    }
    case "AdoptLegacyJevSecret": {
      s.k8sSecretGen["ai-jev-mcp"] = 1;
      break;
    }
    case "AcquireEnableLease": {
      const [a, p] = params;
      s.leaseHolder = a;
      s.leaseOp = "Enable";
      s.leasePlugin = p;
      break;
    }
    case "CommitEnableOrConfigure": {
      const [, p] = params;
      const nextRev = s.gitHeadRev + 1;
      const nextTree = cloneState(s.gitTreeAtRev[revTag(s.gitHeadRev)]);
      nextTree[p] = true;
      s.gitHeadRev = nextRev;
      s.gitTreeAtRev[revTag(nextRev)] = nextTree;
      s.gitLastEnableRev[p] = nextRev;
      s.gitSecretNonce[p] = s.k8sSecretGen[p];
      s.pluginCacheStatus[p] = computePluginStatus(
        true,
        s.liveHelmState[p],
        s.gitLastDeleteRev[p] > 0
      );
      s.jevActiveRoute = computeJevRoute(
        nextTree["ai-jev-mcp"],
        s.liveHelmState["ai-jev-mcp"],
        s.k8sSecretGen["ai-jev-mcp"],
        s.legacyJevReady
      );
      if (s.jevActiveRoute === "Harness") s.everHarnessJevActive = true;
      s.leaseHolder = "None";
      s.leaseOp = "None";
      s.leasePlugin = "None";
      break;
    }
    case "AcquireDisableLease": {
      const [a, p] = params;
      s.leaseHolder = a;
      s.leaseOp = "Disable";
      s.leasePlugin = p;
      break;
    }
    case "CommitDisablePlugin": {
      const [, p] = params;
      const nextRev = s.gitHeadRev + 1;
      const nextTree = cloneState(s.gitTreeAtRev[revTag(s.gitHeadRev)]);
      nextTree[p] = false;
      s.gitHeadRev = nextRev;
      s.gitTreeAtRev[revTag(nextRev)] = nextTree;
      s.gitLastDeleteRev[p] = nextRev;
      s.pluginCacheStatus[p] = computePluginStatus(false, s.liveHelmState[p], true);
      s.jevActiveRoute = computeJevRoute(
        nextTree["ai-jev-mcp"],
        s.liveHelmState["ai-jev-mcp"],
        s.k8sSecretGen["ai-jev-mcp"],
        s.legacyJevReady
      );
      s.leaseHolder = "None";
      s.leaseOp = "None";
      s.leasePlugin = "None";
      break;
    }
    case "AbortLease": {
      s.leaseHolder = "None";
      s.leaseOp = "None";
      s.leasePlugin = "None";
      break;
    }
    case "FluxFetchGit": {
      const [r] = params;
      s.fluxGitRev = r;
      break;
    }
    case "FluxBeginReconcile": {
      s.ksReconciling = true;
      break;
    }
    case "FluxFinishReconcile": {
      const [orphanOnPrune] = params;
      const appliedTree = s.gitTreeAtRev[revTag(s.fluxGitRev)];
      const headTree = s.gitTreeAtRev[revTag(s.gitHeadRev)];
      s.ksAppliedRev = s.fluxGitRev;
      s.ksReconciling = false;
      for (const p of PLUGINS) {
        const curHelm = s.liveHelmState[p];
        if (appliedTree[p]) {
          s.liveHelmState[p] = curHelm === "Ready" ? "Ready" : "Installing";
        } else if (curHelm === "Absent") {
          s.liveHelmState[p] = "Absent";
        } else {
          s.liveHelmState[p] = orphanOnPrune ? "SuspendedOrphan" : "Uninstalling";
        }
        if (s.cpOnline) {
          s.pluginCacheStatus[p] = computePluginStatus(
            headTree[p],
            s.liveHelmState[p],
            s.gitLastDeleteRev[p] > 0
          );
        }
      }
      if (s.cpOnline) {
        s.jevActiveRoute = computeJevRoute(
          headTree["ai-jev-mcp"],
          s.liveHelmState["ai-jev-mcp"],
          s.k8sSecretGen["ai-jev-mcp"],
          s.legacyJevReady
        );
        if (s.jevActiveRoute === "Harness") s.everHarnessJevActive = true;
      }
      break;
    }
    case "HelmInstallReady": {
      const [p] = params;
      s.liveHelmState[p] = "Ready";
      const headTree = s.gitTreeAtRev[revTag(s.gitHeadRev)];
      if (s.cpOnline) {
        s.pluginCacheStatus[p] = computePluginStatus(
          headTree[p],
          "Ready",
          s.gitLastDeleteRev[p] > 0
        );
        s.jevActiveRoute = computeJevRoute(
          headTree["ai-jev-mcp"],
          s.liveHelmState["ai-jev-mcp"],
          s.k8sSecretGen["ai-jev-mcp"],
          s.legacyJevReady
        );
        if (s.jevActiveRoute === "Harness") s.everHarnessJevActive = true;
      }
      break;
    }
    case "HelmInstallDegraded": {
      const [p] = params;
      s.liveHelmState[p] = "Degraded";
      const headTree = s.gitTreeAtRev[revTag(s.gitHeadRev)];
      if (s.cpOnline) {
        s.pluginCacheStatus[p] = computePluginStatus(
          headTree[p],
          "Degraded",
          s.gitLastDeleteRev[p] > 0
        );
      }
      break;
    }
    case "CleanupOrphanedHelmRelease": {
      const [p] = params;
      s.liveHelmState[p] = "Uninstalling";
      const headTree = s.gitTreeAtRev[revTag(s.gitHeadRev)];
      s.pluginCacheStatus[p] = computePluginStatus(
        headTree[p],
        "Uninstalling",
        s.gitLastDeleteRev[p] > 0
      );
      s.jevActiveRoute = computeJevRoute(
        headTree["ai-jev-mcp"],
        s.liveHelmState["ai-jev-mcp"],
        s.k8sSecretGen["ai-jev-mcp"],
        s.legacyJevReady
      );
      break;
    }
    case "HelmFinishUninstall": {
      const [p] = params;
      s.liveHelmState[p] = "Absent";
      const headTree = s.gitTreeAtRev[revTag(s.gitHeadRev)];
      if (s.cpOnline) {
        s.pluginCacheStatus[p] = computePluginStatus(
          headTree[p],
          "Absent",
          s.gitLastDeleteRev[p] > 0
        );
        s.jevActiveRoute = computeJevRoute(
          headTree["ai-jev-mcp"],
          s.liveHelmState["ai-jev-mcp"],
          s.k8sSecretGen["ai-jev-mcp"],
          s.legacyJevReady
        );
      }
      break;
    }
    case "RetireLegacyJev": {
      s.legacyJevReady = false;
      break;
    }
    case "CrashControlPlane": {
      s.cpOnline = false;
      s.leaseHolder = "None";
      s.leaseOp = "None";
      s.leasePlugin = "None";
      s.pluginCacheStatus = { "ai-jev-mcp": "Available", "ext-dns-dhcp": "Available" };
      break;
    }
    case "RecoverControlPlane": {
      s.cpOnline = true;
      const headTree = s.gitTreeAtRev[revTag(s.gitHeadRev)];
      for (const p of PLUGINS) {
        s.pluginCacheStatus[p] = computePluginStatus(
          headTree[p],
          s.liveHelmState[p],
          s.gitLastDeleteRev[p] > 0
        );
      }
      s.jevActiveRoute = computeJevRoute(
        headTree["ai-jev-mcp"],
        s.liveHelmState["ai-jev-mcp"],
        s.k8sSecretGen["ai-jev-mcp"],
        s.legacyJevReady
      );
      if (s.jevActiveRoute === "Harness") s.everHarnessJevActive = true;
      break;
    }
    default:
      throw new Error(`Unknown action ${action}`);
  }
  return s;
}

function buildTraceLines(steps) {
  let cur = initialState();
  const lines = [JSON.stringify({ state: cur })];
  for (const [action, params] of steps) {
    cur = applyStep(cur, action, params);
    const entry = { action };
    if (params && params.length > 0) entry.params = params;
    entry.state = cur;
    lines.push(JSON.stringify(entry));
  }
  return lines.join("\n") + "\n";
}

function buildExpectedPluginTraces() {
  const t1 = buildTraceLines([
    ["UpsertPluginSecret", ["ext-dns-dhcp"]],
    ["AcquireEnableLease", ["op1", "ext-dns-dhcp"]],
    ["CommitEnableOrConfigure", ["op1", "ext-dns-dhcp"]],
    ["FluxFetchGit", [1]],
    ["FluxBeginReconcile", []],
    ["FluxFinishReconcile", [false]],
    ["HelmInstallReady", ["ext-dns-dhcp"]],
    ["UpsertPluginSecret", ["ext-dns-dhcp"]],
    ["AcquireEnableLease", ["op2", "ext-dns-dhcp"]],
    ["CommitEnableOrConfigure", ["op2", "ext-dns-dhcp"]],
    ["FluxFetchGit", [2]],
    ["FluxBeginReconcile", []],
    ["FluxFinishReconcile", [false]],
    ["AcquireDisableLease", ["op1", "ext-dns-dhcp"]],
    ["AbortLease", ["op1"]],
    ["AcquireDisableLease", ["op1", "ext-dns-dhcp"]],
    ["CommitDisablePlugin", ["op1", "ext-dns-dhcp"]],
    ["FluxFetchGit", [3]],
    ["FluxBeginReconcile", []],
    ["FluxFinishReconcile", [true]],
    ["CleanupOrphanedHelmRelease", ["ext-dns-dhcp"]],
    ["HelmFinishUninstall", ["ext-dns-dhcp"]],
  ]);

  const t2 = buildTraceLines([
    ["UpsertPluginSecret", ["ext-dns-dhcp"]],
    ["AcquireEnableLease", ["op1", "ext-dns-dhcp"]],
    ["CommitEnableOrConfigure", ["op1", "ext-dns-dhcp"]],
    ["FluxFetchGit", [1]],
    ["FluxBeginReconcile", []],
    ["FluxFinishReconcile", [false]],
    ["HelmInstallReady", ["ext-dns-dhcp"]],
    ["AcquireDisableLease", ["op1", "ext-dns-dhcp"]],
    ["CommitDisablePlugin", ["op1", "ext-dns-dhcp"]],
    ["FluxFetchGit", [2]],
    ["AcquireEnableLease", ["op2", "ext-dns-dhcp"]],
    ["CommitEnableOrConfigure", ["op2", "ext-dns-dhcp"]],
    ["FluxBeginReconcile", []],
    ["FluxFinishReconcile", [true]],
    ["FluxFetchGit", [3]],
    ["FluxBeginReconcile", []],
    ["FluxFinishReconcile", [false]],
    ["HelmInstallReady", ["ext-dns-dhcp"]],
    ["AcquireDisableLease", ["op1", "ext-dns-dhcp"]],
    ["CommitDisablePlugin", ["op1", "ext-dns-dhcp"]],
    ["FluxFetchGit", [4]],
    ["FluxBeginReconcile", []],
    ["FluxFinishReconcile", [true]],
    ["CleanupOrphanedHelmRelease", ["ext-dns-dhcp"]],
    ["HelmFinishUninstall", ["ext-dns-dhcp"]],
  ]);

  const t3 = buildTraceLines([
    ["AdoptLegacyJevSecret", []],
    ["AcquireEnableLease", ["op1", "ai-jev-mcp"]],
    ["CommitEnableOrConfigure", ["op1", "ai-jev-mcp"]],
    ["FluxFetchGit", [1]],
    ["FluxBeginReconcile", []],
    ["FluxFinishReconcile", [false]],
    ["CrashControlPlane", []],
    ["HelmInstallReady", ["ai-jev-mcp"]],
    ["RecoverControlPlane", []],
    ["RetireLegacyJev", []],
    ["AcquireDisableLease", ["op2", "ai-jev-mcp"]],
    ["CommitDisablePlugin", ["op2", "ai-jev-mcp"]],
    ["FluxFetchGit", [2]],
    ["FluxBeginReconcile", []],
    ["FluxFinishReconcile", [false]],
    ["HelmFinishUninstall", ["ai-jev-mcp"]],
  ]);

  return {
    "plugin_01_enable_secret_reconcile_and_disable_uninstall.ndjson": t1,
    "plugin_02_rapid_disable_reenable_race_blocks_orphan_delete.ndjson": t2,
    "plugin_03_jev_adoption_dynamic_routing_and_crash_recovery.ndjson": t3,
  };
}

export function runPluginLifecycleChecks(tracesDir) {
  const expected = buildExpectedPluginTraces();
  for (const [fileName, want] of Object.entries(expected)) {
    const tracePath = path.join(tracesDir, fileName);
    if (!fs.existsSync(tracePath)) {
      throw new Error(`Missing trace file: ${tracePath}`);
    }
    const got = fs.readFileSync(tracePath, "utf8");
    if (got !== want) {
      throw new Error(`Trace content mismatch for ${fileName}`);
    }
  }
  return Object.keys(expected);
}

const MUTATION_CASES = [
  {
    name: "PMUT-1-precommit-live-helmrelease-mutation-on-disable",
    expectedInvariant: "NeverPreCommitLiveHelmMutation",
    target: [
      "AcquireDisableLease(a, p) ==",
      "    /\\ cpOnline = TRUE",
      '    /\\ leaseHolder = "None"',
      "    /\\ gitHeadRev < MaxRev",
      "    /\\ gitTreeAtRev[RevTag(gitHeadRev)][p] = TRUE",
      "    /\\ leaseHolder' = a",
      '    /\\ leaseOp\' = "Disable"',
      "    /\\ leasePlugin' = p",
      "    /\\ UNCHANGED <<",
      "        cpOnline, preCommitLiveMutated, gitHeadRev, gitTreeAtRev,",
      "        gitLastEnableRev, gitLastDeleteRev, gitSecretNonce,",
      "        gitHasPlaintextSecret, rpcExposedSecretValue, k8sSecretGen,",
      "        fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,",
      "        orphanCleanedWhileInvalid, pluginCacheStatus, legacyJevReady,",
      "        everHarnessJevActive, jevActiveRoute",
      "       >>",
    ].join("\n"),
    replacement: [
      "AcquireDisableLease(a, p) ==",
      "    /\\ cpOnline = TRUE",
      '    /\\ leaseHolder = "None"',
      "    /\\ gitHeadRev < MaxRev",
      "    /\\ gitTreeAtRev[RevTag(gitHeadRev)][p] = TRUE",
      "    /\\ leaseHolder' = a",
      '    /\\ leaseOp\' = "Disable"',
      "    /\\ leasePlugin' = p",
      '    /\\ liveHelmState\' = [liveHelmState EXCEPT ![p] = IF liveHelmState[p] = "Absent" THEN "Absent" ELSE "Uninstalling"]',
      "    /\\ UNCHANGED <<",
      "        cpOnline, preCommitLiveMutated, gitHeadRev, gitTreeAtRev,",
      "        gitLastEnableRev, gitLastDeleteRev, gitSecretNonce,",
      "        gitHasPlaintextSecret, rpcExposedSecretValue, k8sSecretGen,",
      "        fluxGitRev, ksAppliedRev, ksReconciling,",
      "        orphanCleanedWhileInvalid, pluginCacheStatus, legacyJevReady,",
      "        everHarnessJevActive, jevActiveRoute",
      "       >>",
    ].join("\n"),
  },
  {
    name: "PMUT-2-orphan-cleanup-ignores-rapid-reenable-head-check",
    expectedInvariant: "OrphanUninstallRequiresFluxConvergence",
    target: [
      "    /\\ IsPathDeletedAndConverged(",
      "        p, gitHeadRev, fluxGitRev, ksAppliedRev, ksReconciling,",
      "        gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev)",
    ].join("\n"),
    replacement: [
      "    /\\ ksAppliedRev > 0",
      "    /\\ ~gitTreeAtRev[RevTag(ksAppliedRev)][p]",
    ].join("\n"),
  },
  {
    name: "PMUT-3-orphan-cleanup-accepts-stale-previous-deletion-revision",
    expectedInvariant: "OrphanUninstallRequiresFluxConvergence",
    target: [
      "    /\\ lastDelMap[p] <= fGitRev",
      "    /\\ lastDelMap[p] <= kAppRev",
      "    /\\ lastEnMap[p] < lastDelMap[p]",
    ].join("\n"),
    replacement: "    /\\ lastEnMap[p] < lastDelMap[p]",
  },
  {
    name: "PMUT-4-plaintext-secret-committed-to-git-on-enable",
    expectedInvariant: "ZeroPlaintextSecretsInGitAndRpc",
    target: [
      "          /\\ gitSecretNonce' = [gitSecretNonce EXCEPT ![p] = k8sSecretGen[p]]",
      "          /\\ pluginCacheStatus' = [pluginCacheStatus EXCEPT ![p] = nextStatus]",
      "          /\\ jevActiveRoute' = nextJevRoute",
      '          /\\ everHarnessJevActive\' = (everHarnessJevActive \\/ nextJevRoute = "Harness")',
      '          /\\ leaseHolder\' = "None"',
      '          /\\ leaseOp\' = "None"',
      '          /\\ leasePlugin\' = "None"',
      "          /\\ UNCHANGED <<",
      "              cpOnline, preCommitLiveMutated, gitLastDeleteRev,",
      "              gitHasPlaintextSecret, rpcExposedSecretValue, k8sSecretGen,",
    ].join("\n"),
    replacement: [
      "          /\\ gitSecretNonce' = [gitSecretNonce EXCEPT ![p] = k8sSecretGen[p]]",
      "          /\\ gitHasPlaintextSecret' = [gitHasPlaintextSecret EXCEPT ![p] = TRUE]",
      "          /\\ pluginCacheStatus' = [pluginCacheStatus EXCEPT ![p] = nextStatus]",
      "          /\\ jevActiveRoute' = nextJevRoute",
      '          /\\ everHarnessJevActive\' = (everHarnessJevActive \\/ nextJevRoute = "Harness")',
      '          /\\ leaseHolder\' = "None"',
      '          /\\ leaseOp\' = "None"',
      '          /\\ leasePlugin\' = "None"',
      "          /\\ UNCHANGED <<",
      "              cpOnline, preCommitLiveMutated, gitLastDeleteRev,",
      "              rpcExposedSecretValue, k8sSecretGen,",
    ].join("\n"),
  },
  {
    name: "PMUT-5-enable-marks-plugin-active-before-helmrelease-ready",
    expectedInvariant: "ActiveStatusRequiresReadyHelmAndGitDesired",
    target:
      "nextStatus == ComputePluginStatus(TRUE, liveHelmState[p], gitLastDeleteRev[p] > 0)",
    replacement: 'nextStatus == "Active"',
  },
  {
    name: "PMUT-6-enable-without-configured-k8s-secret",
    expectedInvariant: "EnabledPluginRequiresConfiguredSecret",
    target: [
      "AcquireEnableLease(a, p) ==",
      "    /\\ cpOnline = TRUE",
      '    /\\ leaseHolder = "None"',
      "    /\\ gitHeadRev < MaxRev",
      "    /\\ k8sSecretGen[p] >= 1",
    ].join("\n"),
    replacement: [
      "AcquireEnableLease(a, p) ==",
      "    /\\ cpOnline = TRUE",
      '    /\\ leaseHolder = "None"',
      "    /\\ gitHeadRev < MaxRev",
    ].join("\n"),
  },
  {
    name: "PMUT-7-jev-router-switches-to-harness-before-pod-ready",
    expectedInvariant: "JevRouteConsistency",
    target: [
      "ComputeJevRoute(desiredJev, helmJev, secGenJev, legReady) ==",
      '    IF desiredJev /\\ helmJev = "Ready" /\\ secGenJev >= 1',
    ].join("\n"),
    replacement: [
      "ComputeJevRoute(desiredJev, helmJev, secGenJev, legReady) ==",
      "    IF desiredJev /\\ secGenJev >= 1",
    ].join("\n"),
  },
  {
    name: "PMUT-8-legacy-jev-retired-before-harness-active",
    expectedInvariant: "LegacyJevNeverRetiredBeforeHarnessActive",
    target: [
      "RetireLegacyJev ==",
      "    /\\ cpOnline = TRUE",
      "    /\\ legacyJevReady = TRUE",
      '    /\\ gitTreeAtRev[RevTag(gitHeadRev)]["ai-jev-mcp"] = TRUE',
      '    /\\ liveHelmState["ai-jev-mcp"] = "Ready"',
      '    /\\ k8sSecretGen["ai-jev-mcp"] >= 1',
      '    /\\ jevActiveRoute = "Harness"',
      "    /\\ legacyJevReady' = FALSE",
      "    /\\ UNCHANGED <<",
      "        cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,",
      "        gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,",
      "        gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,",
      "        k8sSecretGen, fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,",
      "        orphanCleanedWhileInvalid, pluginCacheStatus, everHarnessJevActive,",
      "        jevActiveRoute",
      "       >>",
    ].join("\n"),
    replacement: [
      "RetireLegacyJev ==",
      "    /\\ cpOnline = TRUE",
      "    /\\ legacyJevReady = TRUE",
      "    /\\ legacyJevReady' = FALSE",
      '    /\\ jevActiveRoute\' = ComputeJevRoute(gitTreeAtRev[RevTag(gitHeadRev)]["ai-jev-mcp"], liveHelmState["ai-jev-mcp"], k8sSecretGen["ai-jev-mcp"], FALSE)',
      "    /\\ UNCHANGED <<",
      "        cpOnline, leaseHolder, leaseOp, leasePlugin, preCommitLiveMutated,",
      "        gitHeadRev, gitTreeAtRev, gitLastEnableRev, gitLastDeleteRev,",
      "        gitSecretNonce, gitHasPlaintextSecret, rpcExposedSecretValue,",
      "        k8sSecretGen, fluxGitRev, ksAppliedRev, ksReconciling, liveHelmState,",
      "        orphanCleanedWhileInvalid, pluginCacheStatus, everHarnessJevActive",
      "       >>",
    ].join("\n"),
  },
];

function applyExactReplacement(src, target, replacement, label) {
  if (!src.includes(target)) {
    throw new Error(`${label}: target block not found in PluginLifecycle.tla`);
  }
  return src.replace(target, replacement);
}

export function verifyPluginConformAndMutations(baseDir) {
  const tracesDir = path.join(baseDir, "traces");
  const traceFiles = runPluginLifecycleChecks(tracesDir);

  for (const tf of traceFiles) {
    const tracePath = path.join(tracesDir, tf);
    const obsCount = fs.readFileSync(tracePath, "utf8").trim().split(/\r?\n/).length;
    const res = spawnSync(
      "everystate",
      ["conform", "-config", "PluginLifecycle.cfg", "-trace", tracePath, "PluginLifecycle.tla"],
      { cwd: baseDir, encoding: "utf8" }
    );
    if (res.status !== 0) {
      throw new Error(
        `conform failed on ${tf} (exit ${res.status}):\n${res.stdout}\n${res.stderr}`
      );
    }
    console.log(`CONFORM_PASS ${tf} (${obsCount} observations, exit 0)`);
  }

  const tlaSource = fs.readFileSync(path.join(baseDir, "PluginLifecycle.tla"), "utf8");
  const cfgSource = fs.readFileSync(path.join(baseDir, "PluginLifecycle.cfg"), "utf8");
  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "ark-plugin-lifecycle-mut-"));

  try {
    for (const tc of MUTATION_CASES) {
      let mutated = applyExactReplacement(tlaSource, tc.target, tc.replacement, tc.name);
      if (tc.name === "PMUT-6-enable-without-configured-k8s-secret") {
        mutated = applyExactReplacement(
          mutated,
          "    /\\ gitHeadRev < MaxRev\n    /\\ k8sSecretGen[p] >= 1\n    /\\ LET nextRev",
          "    /\\ gitHeadRev < MaxRev\n    /\\ LET nextRev",
          tc.name + "-commit"
        );
      }
      if (tc.name === "PMUT-7-jev-router-switches-to-harness-before-pod-ready") {
        mutated = tlaSource.replace(
          'nextJevRoute == ComputeJevRoute(\n                nextTree["ai-jev-mcp"],\n                liveHelmState["ai-jev-mcp"],\n                k8sSecretGen["ai-jev-mcp"],\n                legacyJevReady\n           )',
          'nextJevRoute == IF nextTree["ai-jev-mcp"] THEN "Harness" ELSE ComputeJevRoute(FALSE, liveHelmState["ai-jev-mcp"], k8sSecretGen["ai-jev-mcp"], legacyJevReady)'
        );
      }
      const caseDir = path.join(tmpRoot, tc.name);
      fs.mkdirSync(caseDir, { recursive: true });
      fs.writeFileSync(path.join(caseDir, "PluginLifecycle.tla"), mutated, "utf8");
      fs.writeFileSync(path.join(caseDir, "PluginLifecycle.cfg"), cfgSource, "utf8");
      const res = spawnSync(
        "everystate",
        ["-workers", "auto", "-config", "PluginLifecycle.cfg", "PluginLifecycle.tla"],
        { cwd: caseDir, encoding: "utf8" }
      );
      if (res.status !== 12) {
        throw new Error(
          `${tc.name}: expected exit 12, got ${res.status}\n${res.stdout}\n${res.stderr}`
        );
      }
      const combined = `${res.stdout || ""}\n${res.stderr || ""}`;
      if (!combined.includes(tc.expectedInvariant)) {
        throw new Error(
          `${tc.name}: expected invariant ${tc.expectedInvariant} in output:\n${combined}`
        );
      }
      console.log(`MUTATION_CAUGHT ${tc.name} -> ${tc.expectedInvariant} (exit 12)`);
    }
  } finally {
    fs.rmSync(tmpRoot, { recursive: true, force: true });
  }
  console.log(`ALL_PLUGIN_LIFECYCLE_MUTATIONS_CAUGHT (${MUTATION_CASES.length}/${MUTATION_CASES.length} exit 12)`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const baseDir = process.argv[2]
    ? path.resolve(process.argv[2])
    : path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../../specs/tla");
  verifyPluginConformAndMutations(baseDir);
}
