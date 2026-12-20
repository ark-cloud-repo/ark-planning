import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

function cloneState(s) {
  return JSON.parse(JSON.stringify(s));
}

function addSet(arr, item) {
  const next = Array.from(new Set([...arr, item]));
  next.sort();
  return next;
}

function initialState(allowPrivateLan) {
  return {
    allowPrivateLan,
    checkpointHasSecret: { m1: false, m2: false },
    checkpointRegressed: { m1: false, m2: false },
    checkpointVer: { m1: 0, m2: 0 },
    deltaPasses: { m1: 0, m2: 0 },
    gitVmCommitted: { m1: false, m2: false },
    identityFence: { id1: "None", id2: "None" },
    jobEndpointClass: { m1: "None", m2: "None" },
    jobIdentity: { m1: "None", m2: "None" },
    migratorOnline: true,
    nativeGitVmPresent: { id1: false, id2: false },
    phase: { m1: "Absent", m2: "Absent" },
    sourceConfigDisksMutated: { m1: false, m2: false },
    sourceVmRunning: { m1: false, m2: false },
    sourceVmUntouched: { m1: true, m2: true },
    targetDvState: { m1: "Absent", m2: "Absent" },
    targetVmActive: { m1: false, m2: false },
    visitedPhases: { m1: [], m2: [] },
  };
}

function applyStep(prev, action, params = []) {
  const s = cloneState(prev);
  switch (action) {
    case "CreateNativeGitOpsVm": {
      const [id] = params;
      s.nativeGitVmPresent[id] = true;
      break;
    }
    case "DeleteNativeGitOpsVm": {
      const [id] = params;
      s.nativeGitVmPresent[id] = false;
      break;
    }
    case "StartMigration": {
      const [j, id, ep] = params;
      s.identityFence[id] = j;
      s.phase[j] = "Inventory";
      s.jobIdentity[j] = id;
      s.jobEndpointClass[j] = ep;
      s.visitedPhases[j] = ["Inventory"];
      s.deltaPasses[j] = 0;
      s.sourceVmRunning[j] = true;
      s.sourceConfigDisksMutated[j] = false;
      s.sourceVmUntouched[j] = true;
      s.targetDvState[j] = "Absent";
      s.gitVmCommitted[j] = false;
      s.targetVmActive[j] = false;
      s.checkpointVer[j] = 0;
      break;
    }
    case "BeginBaseCopy": {
      const [j] = params;
      s.phase[j] = "BaseCopy";
      s.visitedPhases[j] = addSet(s.visitedPhases[j], "BaseCopy");
      s.targetDvState[j] = "Uploading";
      s.checkpointVer[j] += 1;
      break;
    }
    case "EnterDeltaSync": {
      const [j] = params;
      s.phase[j] = "DeltaSync";
      s.visitedPhases[j] = addSet(s.visitedPhases[j], "DeltaSync");
      s.checkpointVer[j] += 1;
      break;
    }
    case "IterateDeltaSync": {
      const [j] = params;
      s.deltaPasses[j] += 1;
      s.checkpointVer[j] += 1;
      break;
    }
    case "QuiesceSourceForCutover": {
      const [j] = params;
      s.phase[j] = "CutoverQuiesce";
      s.visitedPhases[j] = addSet(s.visitedPhases[j], "CutoverQuiesce");
      s.sourceVmRunning[j] = false;
      s.checkpointVer[j] += 1;
      break;
    }
    case "RunVirtIOInjectAndFinalizeDv": {
      const [j] = params;
      s.phase[j] = "VirtIOInject";
      s.visitedPhases[j] = addSet(s.visitedPhases[j], "VirtIOInject");
      s.targetDvState[j] = "Ready";
      s.checkpointVer[j] += 1;
      break;
    }
    case "CommitAndBootCutoverVm": {
      const [j] = params;
      const id = s.jobIdentity[j];
      s.phase[j] = "CutoverBoot";
      s.visitedPhases[j] = addSet(s.visitedPhases[j], "CutoverBoot");
      s.sourceVmUntouched[j] = false;
      s.gitVmCommitted[j] = true;
      s.targetVmActive[j] = true;
      s.identityFence[id] = "None";
      s.checkpointVer[j] += 1;
      break;
    }
    case "CompleteMigration": {
      const [j] = params;
      s.phase[j] = "Completed";
      s.checkpointVer[j] += 1;
      break;
    }
    case "FailPreCutover": {
      const [j] = params;
      s.phase[j] = "Failed";
      s.checkpointVer[j] += 1;
      break;
    }
    case "FailPostCutoverBoot": {
      const [j] = params;
      s.phase[j] = "Failed";
      s.targetVmActive[j] = false;
      s.checkpointVer[j] += 1;
      break;
    }
    case "CleanupOrphanDataVolume": {
      const [j] = params;
      s.targetDvState[j] = "Absent";
      break;
    }
    case "RollbackPreCutoverMigration": {
      const [j] = params;
      const id = s.jobIdentity[j];
      s.phase[j] = "RolledBack";
      s.sourceVmRunning[j] = true;
      if (s.identityFence[id] === j) s.identityFence[id] = "None";
      s.checkpointVer[j] += 1;
      break;
    }
    case "CrashMigrator": {
      s.migratorOnline = false;
      break;
    }
    case "RecoverMigrator": {
      s.migratorOnline = true;
      break;
    }
    default:
      throw new Error(`Unknown action ${action}`);
  }
  return s;
}

function buildTraceLines(allowPrivateLan, steps) {
  let cur = initialState(allowPrivateLan);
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

function buildExpectedWarmMigrationTraces() {
  const t1 = buildTraceLines(true, [
    ["StartMigration", ["m1", "id1", "PrivateLAN"]],
    ["BeginBaseCopy", ["m1"]],
    ["EnterDeltaSync", ["m1"]],
    ["IterateDeltaSync", ["m1"]],
    ["QuiesceSourceForCutover", ["m1"]],
    ["RunVirtIOInjectAndFinalizeDv", ["m1"]],
    ["CommitAndBootCutoverVm", ["m1"]],
    ["CompleteMigration", ["m1"]],
  ]);

  const t2 = buildTraceLines(false, [
    ["StartMigration", ["m1", "id1", "PublicOrPinnedHTTPS"]],
    ["BeginBaseCopy", ["m1"]],
    ["EnterDeltaSync", ["m1"]],
    ["QuiesceSourceForCutover", ["m1"]],
    ["RunVirtIOInjectAndFinalizeDv", ["m1"]],
    ["FailPreCutover", ["m1"]],
    ["CleanupOrphanDataVolume", ["m1"]],
    ["RollbackPreCutoverMigration", ["m1"]],
    ["CreateNativeGitOpsVm", ["id1"]],
  ]);

  const t3 = buildTraceLines(true, [
    ["CreateNativeGitOpsVm", ["id1"]],
    ["StartMigration", ["m2", "id2", "PrivateLAN"]],
    ["BeginBaseCopy", ["m2"]],
    ["CrashMigrator", []],
    ["RecoverMigrator", []],
    ["EnterDeltaSync", ["m2"]],
    ["DeleteNativeGitOpsVm", ["id1"]],
    ["StartMigration", ["m1", "id1", "PrivateLAN"]],
    ["BeginBaseCopy", ["m1"]],
    ["QuiesceSourceForCutover", ["m2"]],
    ["RunVirtIOInjectAndFinalizeDv", ["m2"]],
    ["CommitAndBootCutoverVm", ["m2"]],
    ["CompleteMigration", ["m2"]],
  ]);

  const t4 = buildTraceLines(true, [
    ["StartMigration", ["m1", "id1", "PrivateLAN"]],
    ["BeginBaseCopy", ["m1"]],
    ["EnterDeltaSync", ["m1"]],
    ["QuiesceSourceForCutover", ["m1"]],
    ["RunVirtIOInjectAndFinalizeDv", ["m1"]],
    ["CommitAndBootCutoverVm", ["m1"]],
    ["FailPostCutoverBoot", ["m1"]],
  ]);

  return {
    "migration_01_proxmox_happy_path_cutover_and_complete.ndjson": t1,
    "migration_02_precutover_rollback_and_orphan_dv_cleanup.ndjson": t2,
    "migration_03_mac_ip_conflict_fence_and_crash_resume.ndjson": t3,
    "migration_04_post_cutover_failure_forbids_unsafe_rollback.ndjson": t4,
  };
}

export function runWarmMigrationChecks(tracesDir) {
  const expected = buildExpectedWarmMigrationTraces();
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
    name: "WMUT-1-source-vm-stopped-during-basecopy-precutover",
    expectedInvariant: "SourceVmUntouchedPreCutover",
    target: [
      '       IN /\\ phase\' = [phase EXCEPT ![j] = "BaseCopy"]',
      '          /\\ visitedPhases\' = [visitedPhases EXCEPT ![j] = visitedPhases[j] \\cup {"BaseCopy"}]',
      '          /\\ targetDvState\' = [targetDvState EXCEPT ![j] = "Uploading"]',
      "          /\\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \\/ nextVer < checkpointVer[j])]",
      "          /\\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]",
      "          /\\ UNCHANGED <<",
      "              allowPrivateLan, migratorOnline, nativeGitVmPresent,",
      "              identityFence, jobIdentity, jobEndpointClass, deltaPasses,",
      "              sourceVmRunning, sourceConfigDisksMutated, sourceVmUntouched,",
    ].join("\n"),
    replacement: [
      '       IN /\\ phase\' = [phase EXCEPT ![j] = "BaseCopy"]',
      '          /\\ visitedPhases\' = [visitedPhases EXCEPT ![j] = visitedPhases[j] \\cup {"BaseCopy"}]',
      '          /\\ targetDvState\' = [targetDvState EXCEPT ![j] = "Uploading"]',
      "          /\\ sourceVmRunning' = [sourceVmRunning EXCEPT ![j] = FALSE]",
      "          /\\ checkpointRegressed' = [checkpointRegressed EXCEPT ![j] = (checkpointRegressed[j] \\/ nextVer < checkpointVer[j])]",
      "          /\\ checkpointVer' = [checkpointVer EXCEPT ![j] = nextVer]",
      "          /\\ UNCHANGED <<",
      "              allowPrivateLan, migratorOnline, nativeGitVmPresent,",
      "              identityFence, jobIdentity, jobEndpointClass, deltaPasses,",
      "              sourceConfigDisksMutated, sourceVmUntouched,",
    ].join("\n"),
  },
  {
    name: "WMUT-2-cutover-boots-target-while-source-still-running-split-brain",
    expectedInvariant: "NoSplitBrainActiveVm",
    target: [
      "CommitAndBootCutoverVm(j) ==",
      "    /\\ migratorOnline = TRUE",
      '    /\\ phase[j] = "VirtIOInject"',
      '    /\\ {"Inventory", "BaseCopy", "DeltaSync", "CutoverQuiesce", "VirtIOInject"} \\subseteq visitedPhases[j]',
      "    /\\ checkpointVer[j] < MaxCheckpointVer",
      "    /\\ sourceVmRunning[j] = FALSE",
      "    /\\ sourceVmUntouched[j] = TRUE",
      '    /\\ targetDvState[j] = "Ready"',
    ].join("\n"),
    replacement: [
      "CommitAndBootCutoverVm(j) ==",
      "    /\\ migratorOnline = TRUE",
      '    /\\ phase[j] = "DeltaSync"',
      "    /\\ checkpointVer[j] < MaxCheckpointVer",
      "    /\\ sourceVmUntouched[j] = TRUE",
    ].join("\n"),
  },
  {
    name: "WMUT-3-unsafe-rollback-allowed-after-post-cutover-failure",
    expectedInvariant: "RollbackOnlyWhenSourceUntouched",
    target: [
      "CleanupOrphanDataVolume(j) ==",
      "    /\\ migratorOnline = TRUE",
      '    /\\ phase[j] \\in (PreCutoverPhases \\cup {"Failed"})',
      "    /\\ sourceVmUntouched[j] = TRUE",
      "    /\\ ~gitVmCommitted[j]",
      '    /\\ targetDvState[j] /= "Absent"',
      '    /\\ targetDvState\' = [targetDvState EXCEPT ![j] = "Absent"]',
      "    /\\ UNCHANGED <<",
      "        allowPrivateLan, migratorOnline, nativeGitVmPresent, identityFence,",
      "        phase, jobIdentity, jobEndpointClass, visitedPhases, deltaPasses,",
      "        sourceVmRunning, sourceConfigDisksMutated, sourceVmUntouched,",
      "        gitVmCommitted, targetVmActive, checkpointVer, checkpointRegressed,",
      "        checkpointHasSecret",
      "       >>",
      "",
      "RollbackPreCutoverMigration(j) ==",
      "    /\\ migratorOnline = TRUE",
      '    /\\ phase[j] \\in (PreCutoverPhases \\cup {"Failed"})',
      "    /\\ sourceVmUntouched[j] = TRUE",
      '    /\\ ~("CutoverBoot" \\in visitedPhases[j])',
      "    /\\ ~gitVmCommitted[j]",
      "    /\\ ~targetVmActive[j]",
      '    /\\ targetDvState[j] = "Absent"',
    ].join("\n"),
    replacement: [
      "CleanupOrphanDataVolume(j) ==",
      "    /\\ migratorOnline = TRUE",
      '    /\\ phase[j] \\in (PreCutoverPhases \\cup {"Failed"})',
      '    /\\ targetDvState[j] /= "Absent"',
      '    /\\ targetDvState\' = [targetDvState EXCEPT ![j] = "Absent"]',
      "    /\\ UNCHANGED <<",
      "        allowPrivateLan, migratorOnline, nativeGitVmPresent, identityFence,",
      "        phase, jobIdentity, jobEndpointClass, visitedPhases, deltaPasses,",
      "        sourceVmRunning, sourceConfigDisksMutated, sourceVmUntouched,",
      "        gitVmCommitted, targetVmActive, checkpointVer, checkpointRegressed,",
      "        checkpointHasSecret",
      "       >>",
      "",
      "RollbackPreCutoverMigration(j) ==",
      "    /\\ migratorOnline = TRUE",
      '    /\\ phase[j] \\in (PreCutoverPhases \\cup {"Failed"})',
      "    /\\ ~targetVmActive[j]",
      '    /\\ targetDvState[j] = "Absent"',
    ].join("\n"),
  },
  {
    name: "WMUT-4-checkpoint-version-regression-on-migrator-restart",
    expectedInvariant: "CheckpointMonotonicity",
    target: [
      "RecoverMigrator ==",
      "    /\\ migratorOnline = FALSE",
      "    /\\ migratorOnline' = TRUE",
      "    /\\ UNCHANGED <<",
      "        allowPrivateLan, nativeGitVmPresent, identityFence, phase, jobIdentity,",
      "        jobEndpointClass, visitedPhases, deltaPasses, sourceVmRunning,",
      "        sourceConfigDisksMutated, sourceVmUntouched, targetDvState,",
      "        gitVmCommitted, targetVmActive, checkpointVer, checkpointRegressed,",
      "        checkpointHasSecret",
      "       >>",
    ].join("\n"),
    replacement: [
      "RecoverMigrator ==",
      "    /\\ migratorOnline = FALSE",
      "    /\\ migratorOnline' = TRUE",
      "    /\\ checkpointVer' = [j \\in Jobs |-> 0]",
      "    /\\ checkpointRegressed' = [j \\in Jobs |-> (checkpointRegressed[j] \\/ 0 < checkpointVer[j])]",
      "    /\\ UNCHANGED <<",
      "        allowPrivateLan, nativeGitVmPresent, identityFence, phase, jobIdentity,",
      "        jobEndpointClass, visitedPhases, deltaPasses, sourceVmRunning,",
      "        sourceConfigDisksMutated, sourceVmUntouched, targetDvState,",
      "        gitVmCommitted, targetVmActive, checkpointHasSecret",
      "       >>",
    ].join("\n"),
  },
  {
    name: "WMUT-5-rollback-completes-without-cleaning-orphan-datavolume",
    expectedInvariant: "OrphanDataVolumeCleanupOnAbort",
    target: '    /\\ targetDvState[j] = "Absent"\n    /\\ checkpointVer[j] < MaxCheckpointVer',
    replacement: "    /\\ checkpointVer[j] < MaxCheckpointVer",
  },
  {
    name: "WMUT-6-cutover-skips-deltasync-prerequisite",
    expectedInvariant: "CutoverPrerequisitesEnforced",
    target: [
      '    /\\ phase[j] = "DeltaSync"',
      '    /\\ {"Inventory", "BaseCopy", "DeltaSync"} \\subseteq visitedPhases[j]',
    ].join("\n"),
    replacement: [
      '    /\\ phase[j] \\in {"BaseCopy", "DeltaSync"}',
      '    /\\ {"Inventory", "BaseCopy"} \\subseteq visitedPhases[j]',
    ].join("\n"),
  },
  {
    name: "WMUT-7-native-gitops-vm-bypasses-migration-mac-ip-fence",
    expectedInvariant: "MacIpConflictFenceSafety",
    target: [
      "CreateNativeGitOpsVm(id) ==",
      "    /\\ ~nativeGitVmPresent[id]",
      '    /\\ identityFence[id] = "None"',
      "    /\\ ~IdentityInUseByMigrationCommit(id)",
    ].join("\n"),
    replacement: [
      "CreateNativeGitOpsVm(id) ==",
      "    /\\ ~nativeGitVmPresent[id]",
      "    /\\ ~IdentityInUseByMigrationCommit(id)",
    ].join("\n"),
  },
  {
    name: "WMUT-8-ssrf-allows-metadata-or-unapproved-private-lan",
    expectedInvariant: "SsrfAndPrivateLanPolicySafety",
    target: [
      "EndpointAllowed(epClass) ==",
      '    /\\ epClass \\in {"PublicOrPinnedHTTPS", "PrivateLAN"}',
      '    /\\ (epClass = "PrivateLAN" => allowPrivateLan = TRUE)',
    ].join("\n"),
    replacement: "EndpointAllowed(epClass) == TRUE",
  },
  {
    name: "WMUT-9-api-token-persisted-in-checkpoint-json",
    expectedInvariant: "ZeroSecretsInCheckpoints",
    target: [
      "    /\\ checkpointVer' = [checkpointVer EXCEPT ![j] = 0]",
      "    /\\ UNCHANGED <<",
      "        allowPrivateLan, migratorOnline, nativeGitVmPresent,",
      "        checkpointRegressed, checkpointHasSecret",
      "       >>",
    ].join("\n"),
    replacement: [
      "    /\\ checkpointVer' = [checkpointVer EXCEPT ![j] = 0]",
      "    /\\ checkpointHasSecret' = [checkpointHasSecret EXCEPT ![j] = TRUE]",
      "    /\\ UNCHANGED <<",
      "        allowPrivateLan, migratorOnline, nativeGitVmPresent,",
      "        checkpointRegressed",
      "       >>",
    ].join("\n"),
  },
];

function applyExactReplacement(src, target, replacement, label) {
  if (!src.includes(target)) {
    throw new Error(`${label}: target block not found in WarmMigration.tla`);
  }
  return src.replace(target, replacement);
}

export function verifyWarmMigrationConformAndMutations(baseDir) {
  const tracesDir = path.join(baseDir, "traces");
  const traceFiles = runWarmMigrationChecks(tracesDir);

  for (const tf of traceFiles) {
    const tracePath = path.join(tracesDir, tf);
    const obsCount = fs.readFileSync(tracePath, "utf8").trim().split(/\r?\n/).length;
    const res = spawnSync(
      "everystate",
      ["conform", "-config", "WarmMigration.cfg", "-trace", tracePath, "WarmMigration.tla"],
      { cwd: baseDir, encoding: "utf8" }
    );
    if (res.status !== 0) {
      throw new Error(
        `conform failed on ${tf} (exit ${res.status}):\n${res.stdout}\n${res.stderr}`
      );
    }
    console.log(`CONFORM_PASS ${tf} (${obsCount} observations, exit 0)`);
  }

  const tlaSource = fs.readFileSync(path.join(baseDir, "WarmMigration.tla"), "utf8");
  const cfgSource = fs.readFileSync(path.join(baseDir, "WarmMigration.cfg"), "utf8");
  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "ark-warm-migration-mut-"));

  try {
    for (const tc of MUTATION_CASES) {
      let mutated = applyExactReplacement(tlaSource, tc.target, tc.replacement, tc.name);
      if (tc.name === "WMUT-6-cutover-skips-deltasync-prerequisite") {
        mutated = applyExactReplacement(
          mutated,
          '    /\\ {"Inventory", "BaseCopy", "DeltaSync", "CutoverQuiesce"} \\subseteq visitedPhases[j]',
          '    /\\ {"Inventory", "BaseCopy", "CutoverQuiesce"} \\subseteq visitedPhases[j]',
          tc.name + "-stepB"
        );
        mutated = applyExactReplacement(
          mutated,
          '    /\\ {"Inventory", "BaseCopy", "DeltaSync", "CutoverQuiesce", "VirtIOInject"} \\subseteq visitedPhases[j]',
          '    /\\ {"Inventory", "BaseCopy", "CutoverQuiesce", "VirtIOInject"} \\subseteq visitedPhases[j]',
          tc.name + "-stepC"
        );
      }
      const caseDir = path.join(tmpRoot, tc.name);
      fs.mkdirSync(caseDir, { recursive: true });
      fs.writeFileSync(path.join(caseDir, "WarmMigration.tla"), mutated, "utf8");
      fs.writeFileSync(path.join(caseDir, "WarmMigration.cfg"), cfgSource, "utf8");
      const res = spawnSync(
        "everystate",
        ["-workers", "auto", "-config", "WarmMigration.cfg", "WarmMigration.tla"],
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
  console.log(`ALL_WARM_MIGRATION_MUTATIONS_CAUGHT (${MUTATION_CASES.length}/${MUTATION_CASES.length} exit 12)`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const baseDir = process.argv[2]
    ? path.resolve(process.argv[2])
    : path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../../specs/tla");
  verifyWarmMigrationConformAndMutations(baseDir);
}
