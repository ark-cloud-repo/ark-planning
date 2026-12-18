import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const POOLS = ["local-path", "nfs-nas", "longhorn-rwx", "ceph-rbd"];
const PHYS_DISKS = ["id_os", "id_d1", "id_d2", "id_foreign", "id_nostable"];

function loadTrace(tracesDir, name) {
  return fs
    .readFileSync(path.join(tracesDir, name), "utf8")
    .trim()
    .split(/\r?\n/)
    .filter(Boolean)
    .map((line) => JSON.parse(line));
}

function assertStorageInvariants(name, lineNum, cur) {
  for (const id of PHYS_DISKS) {
    if (cur.gitDiskSelector?.[id] === "SlotByPath") {
      throw new Error(`${name}:${lineNum} SlotByPath selector recorded for ${id}`);
    }
  }
  if (
    cur.physDiskState?.id_foreign !== "ForeignData" ||
    cur.gitDiskClaim?.id_foreign !== "None" ||
    (cur.cephClusterDevices || []).includes("id_foreign")
  ) {
    throw new Error(`${name}:${lineNum} id_foreign safety violated`);
  }
  if (
    cur.physDiskState?.id_nostable !== "RawNoStableId" ||
    cur.gitDiskClaim?.id_nostable !== "None" ||
    (cur.cephClusterDevices || []).includes("id_nostable")
  ) {
    throw new Error(`${name}:${lineNum} id_nostable safety violated`);
  }
  if (cur.arkAllocClass === "EmptyDefault") {
    throw new Error(`${name}:${lineNum} arkAllocClass=EmptyDefault`);
  }
  for (const p of POOLS) {
    if (cur.gitPoolState?.[p] === "Tombstoned") {
      if (
        cur.admissionFenceActive?.[p] !== true ||
        cur.livePoolExists?.[p] !== false ||
        cur.pvcPending?.[p] !== false ||
        cur.pvcBound?.[p] !== false ||
        cur.inFlightAllocPool === p
      ) {
        throw new Error(`${name}:${lineNum} tombstoned pool ${p} invariant violated`);
      }
    }
  }
}

function checkStorageTrace(tracesDir, name, steps, forbidden = [], wantFinal = null) {
  const obs = loadTrace(tracesDir, name);
  let idx = 0;
  for (let i = 0; i < obs.length; i++) {
    const cur = obs[i].state;
    const prev = i > 0 ? obs[i - 1].state : null;
    assertStorageInvariants(name, i + 1, cur);
    const act = obs[i].action || "";
    const params = Array.isArray(obs[i].params) ? obs[i].params : [];
    if (act) {
      for (const f of forbidden) {
        const pMatch = f.params === undefined || JSON.stringify(params) === JSON.stringify(f.params);
        if (act === f.a && pMatch) {
          throw new Error(`${name}: forbidden ${act}(${JSON.stringify(params)}) at line ${i + 1}`);
        }
      }
      if (idx < steps.length) {
        const s = steps[idx];
        const pMatch = s.params === undefined || JSON.stringify(params) === JSON.stringify(s.params);
        if (act === s.a && pMatch && (!s.p || s.p(prev, cur))) {
          idx++;
        }
      }
    }
  }
  if (idx !== steps.length) {
    throw new Error(`${name}: missing step #${idx} ${steps[idx].a}(${JSON.stringify(steps[idx].params)})`);
  }
  if (wantFinal) {
    const last = obs[obs.length - 1].state;
    for (const [k, v] of Object.entries(wantFinal)) {
      const actual = JSON.stringify(last[k]);
      const expected = JSON.stringify(v);
      if (actual !== expected) {
        throw new Error(`${name}: final ${k}=${actual}, want ${expected}`);
      }
    }
  }
}

export function runStorageDay2Checks(tracesDir = path.resolve(process.cwd(), "traces")) {
  checkStorageTrace(
    tracesDir,
    "storage_01_stage1_nfs_default_switch_and_resync.ndjson",
    [
      { a: "CreateNfsPool" },
      { a: "SetDefaultStoragePool", params: ["nfs-nas"] },
      { a: "ApplySinglePoolInfra", params: ["local-path"], p: (_, c) => c.liveDefaultPools.length === 0 },
      { a: "StartArkAllocation", params: ["nfs-nas"], p: (_, c) => c.arkAllocClass === "nfs-nas" },
      { a: "CompleteArkAllocation", params: ["nfs-nas"] },
      { a: "ReconcileStage1Bootstrap", p: (_, c) => c.gitDefaultPool === "nfs-nas" },
      { a: "BeginDrainPool", params: ["nfs-nas"] },
      { a: "BindTenantPVC", params: ["nfs-nas"] },
      { a: "AbortDrainPool", params: ["nfs-nas"] },
      { a: "DeleteTenantPVC", params: ["nfs-nas"] },
      { a: "BeginDrainPool", params: ["nfs-nas"] },
      { a: "ActivatePvcAdmissionFence", params: ["nfs-nas"] },
      { a: "FenceLivePoolStorageClass", params: ["nfs-nas"] },
      {
        a: "VerifyZeroPVCsBeforeCommit",
        params: ["nfs-nas"],
        p: (_, c) => c.deleteVerified["nfs-nas"] === true,
      },
      {
        a: "CommitDeletePoolToGit",
        params: ["nfs-nas"],
        p: (_, c) => c.gitPoolState["nfs-nas"] === "Tombstoned" && c.admissionFenceActive["nfs-nas"] === true,
      },
      { a: "ReconcileStorageInfra" },
    ],
    [],
    {
      gitDefaultPool: "local-path",
      liveDefaultPools: ["local-path"],
      infraSynced: true,
    }
  );

  checkStorageTrace(
    tracesDir,
    "storage_02_hci_longhorn_and_single_node_ceph.ndjson",
    [
      { a: "SwapOrReplaceDisk", params: ["id_foreign"] },
      { a: "ReportNodeDisks", params: ["n1", "n1"] },
      { a: "SwapOrReplaceDisk", params: ["id_d1"] },
      {
        a: "ProvisionDiskForLonghorn",
        params: ["sdb", "id_d1"],
        p: (_, c) => c.gitDiskSelector.id_d1 === "HwById",
      },
      { a: "CompleteGuidedTalosMount", params: ["sdb", "id_d1"] },
      {
        a: "ProvisionDiskForRookCeph",
        params: ["sdc", "id_d2"],
        p: (_, c) => c.gitDiskSelector.id_d2 === "HwById",
      },
      {
        a: "ReconcileStorageClusters",
        p: (_, c) => c.cephReplicaSize === 1 && c.cephClusterDevices.includes("id_d2"),
      },
      { a: "BindTenantPVC", params: ["ceph-rbd"] },
    ],
    [],
    {
      cephClusterApplied: true,
      cephReplicaSize: 1,
      cephClusterDevices: ["id_d2"],
    }
  );

  checkStorageTrace(
    tracesDir,
    "storage_03_ha_auto_talos_and_ceph_rep3.ndjson",
    [
      { a: "SetProbeOnline", params: [false] },
      { a: "SetProbeOnline", params: [true] },
      { a: "ProvisionDiskForLonghorn", params: ["sdb", "id_d1"] },
      { a: "ProvisionDiskForRookCeph", params: ["sdc", "id_d2"] },
      { a: "ReconcileStorageClusters", p: (_, c) => c.cephReplicaSize === 3 },
      { a: "SetDefaultStoragePool", params: ["ceph-rbd"] },
      { a: "ApplySinglePoolInfra", params: ["ceph-rbd"], p: (_, c) => c.liveDefaultPools.length === 2 },
      { a: "ReconcileStorageInfra", p: (_, c) => JSON.stringify(c.liveDefaultPools) === '["ceph-rbd"]' },
    ],
    [],
    {
      cephClusterApplied: true,
      cephReplicaSize: 3,
      gitDefaultPool: "ceph-rbd",
      liveDefaultPools: ["ceph-rbd"],
    }
  );

  checkStorageTrace(
    tracesDir,
    "storage_04_drain_pending_pvc_race_abort_and_tombstone.ndjson",
    [
      {
        a: "CreateExternalPendingPVC",
        params: ["nfs-nas"],
        p: (_, c) => c.pvcCreatedWithoutActivePool["nfs-nas"] === true,
      },
      { a: "CleanupExternalPendingPVC", params: ["nfs-nas"] },
      { a: "CreateNfsPool" },
      { a: "BeginDrainPool", params: ["nfs-nas"] },
      {
        a: "CreateExternalPendingPVC",
        params: ["nfs-nas"],
        p: (_, c) => c.pvcPending["nfs-nas"] === true,
      },
      {
        a: "AbortDrainPool",
        params: ["nfs-nas"],
        p: (_, c) => c.gitPoolState["nfs-nas"] === "Active",
      },
      { a: "CleanupExternalPendingPVC", params: ["nfs-nas"] },
      { a: "BeginDrainPool", params: ["nfs-nas"] },
      {
        a: "ActivatePvcAdmissionFence",
        params: ["nfs-nas"],
        p: (_, c) => c.admissionFenceActive["nfs-nas"] === true,
      },
      {
        a: "FenceLivePoolStorageClass",
        params: ["nfs-nas"],
        p: (_, c) => c.livePoolExists["nfs-nas"] === false,
      },
      {
        a: "VerifyZeroPVCsBeforeCommit",
        params: ["nfs-nas"],
        p: (_, c) => c.deleteVerified["nfs-nas"] === true,
      },
      {
        a: "CommitDeletePoolToGit",
        params: ["nfs-nas"],
        p: (_, c) => c.gitPoolState["nfs-nas"] === "Tombstoned",
      },
      { a: "DisableBackend", params: ["nfs"] },
      { a: "ReconcileStorageInfra" },
    ],
    [],
    {
      gitPoolState: {
        "ceph-rbd": "Absent",
        "local-path": "Active",
        "longhorn-rwx": "Absent",
        "nfs-nas": "Tombstoned",
      },
      admissionFenceActive: {
        "ceph-rbd": false,
        "local-path": false,
        "longhorn-rwx": false,
        "nfs-nas": true,
      },
      gitBackendEnabled: {
        "local-path": true,
        longhorn: false,
        nfs: false,
        "rook-ceph": false,
      },
    }
  );

  checkStorageTrace(
    tracesDir,
    "storage_05_same_slot_same_size_swap_blocks_wipe.ndjson",
    [
      {
        a: "ProvisionDiskForRookCeph",
        params: ["sdb", "id_d1"],
        p: (_, c) => c.gitDiskSelector.id_d1 === "HwById",
      },
      {
        a: "SwapOrReplaceDisk",
        params: ["id_foreign"],
        p: (_, c) => c.liveSlotDisk.sdb === "id_foreign",
      },
      { a: "CompleteBackendActivation", params: ["rook-ceph"] },
      {
        a: "ReconcileStorageClusters",
        p: (_, c) =>
          c.diskClaimPhase.id_d1 === "Degraded" &&
          c.physDiskState.id_foreign === "ForeignData" &&
          c.cephClusterDevices.length === 0,
      },
      { a: "ProvisionDiskForLonghorn", params: ["sdc", "id_d2"] },
      { a: "CompleteGuidedTalosMount", params: ["sdc", "id_d2"] },
      {
        a: "ReconcileStorageClusters",
        p: (_, c) => c.diskClaimPhase.id_d2 === "Ready" && c.diskClaimPhase.id_d1 === "Degraded",
      },
    ],
    [],
    {
      cephClusterDevices: [],
      cephClusterApplied: false,
    }
  );

  console.log("ALL_STORAGE_DAY2_TRACE_CHECKS_OK");
}

function applyExactReplacement(source, target, replacement, label) {
  const idx = source.indexOf(target);
  if (idx < 0) {
    throw new Error(`Mutation ${label}: target snippet not found`);
  }
  if (source.indexOf(target, idx + 1) >= 0) {
    throw new Error(`Mutation ${label}: target snippet matched multiple times`);
  }
  const mutated = source.slice(0, idx) + replacement + source.slice(idx + target.length);
  if (mutated === source) {
    throw new Error(`Mutation ${label}: source unchanged`);
  }
  return mutated;
}

const MUTATION_CASES = [
  {
    name: "SMUT-1-ceph-bypath-swap",
    expectedInvariant: "ForeignOrSwappedDiskNeverWiped",
    target: "ResolveClaimTarget(gitDiskSelector[id], ClaimRecordedSlot(id), id, DiskSize(id)) :",
    replacement: 'ResolveClaimTarget("SlotByPath", ClaimRecordedSlot(id), id, DiskSize(id)) :',
  },
  {
    name: "SMUT-2-talos-bypath-swap",
    expectedInvariant: "ForeignOrSwappedDiskNeverWiped",
    target: "LET matched == ResolveClaimTarget(gitDiskSelector[id], slot, id, DiskSize(id))",
    replacement: 'LET matched == ResolveClaimTarget("SlotByPath", slot, id, DiskSize(id))',
  },
  {
    name: "SMUT-2b-nostable-disk",
    expectedInvariant: "ForeignOrSwappedDiskNeverWiped",
    target: 'HasUniqueHwId(id) == (id \\in {"id_os", "id_d1", "id_d2", "id_foreign"})',
    replacement: 'HasUniqueHwId(id) == (id \\in {"id_os", "id_d1", "id_d2", "id_foreign", "id_nostable"})',
  },
  {
    name: "SMUT-3-draining-pending-race",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: "CreateExternalPendingPVC(p) ==\n    /\\ ~admissionFenceActive[p]",
    replacement: 'CreateExternalPendingPVC(p) ==\n    /\\ gitPoolState[p] # "Tombstoned"',
  },
  {
    name: "SMUT-4a-drop-tombstone-fence",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: [
      "CommitDeletePoolToGit(p) ==",
      '    /\\ gitPoolState[p] = "Draining"',
      "    /\\ deleteVerified[p] = TRUE",
      "    /\\ admissionFenceActive[p] = TRUE",
      "    /\\ ~livePoolExists[p]",
      '    /\\ gitPoolState\' = [gitPoolState EXCEPT ![p] = "Tombstoned"]',
      "    /\\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]",
      "    /\\ infraSynced' = FALSE",
      "    /\\ UNCHANGED <<",
      "        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,",
      "        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,",
      "        livePoolExists, gitDefaultPool, liveDefaultPools, admissionFenceActive,",
    ].join("\n"),
    replacement: [
      "CommitDeletePoolToGit(p) ==",
      '    /\\ gitPoolState[p] = "Draining"',
      "    /\\ deleteVerified[p] = TRUE",
      "    /\\ admissionFenceActive[p] = TRUE",
      "    /\\ ~livePoolExists[p]",
      '    /\\ gitPoolState\' = [gitPoolState EXCEPT ![p] = "Tombstoned"]',
      "    /\\ admissionFenceActive' = [admissionFenceActive EXCEPT ![p] = FALSE]",
      "    /\\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]",
      "    /\\ infraSynced' = FALSE",
      "    /\\ UNCHANGED <<",
      "        singleNodeCluster, talosApiConfigured, probeOnline, cachedReportAuthor,",
      "        sysPvcBound, gitBackendEnabled, liveBackendState, crdInstalled,",
      "        livePoolExists, gitDefaultPool, liveDefaultPools,",
    ].join("\n"),
  },
  {
    name: "SMUT-4b-reuse-tombstoned-or-orphan-pool",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: [
      '    /\\ gitPoolState["nfs-nas"] = "Absent"',
      '    /\\ ~admissionFenceActive["nfs-nas"]',
      '    /\\ ~livePoolExists["nfs-nas"]',
      '    /\\ ~pvcPending["nfs-nas"]',
      '    /\\ ~pvcBound["nfs-nas"]',
    ].join("\n"),
    replacement: [
      '    /\\ gitPoolState["nfs-nas"] \\in {"Absent", "Tombstoned"}',
      '    /\\ ~livePoolExists["nfs-nas"]',
      '    /\\ ~pvcBound["nfs-nas"]',
    ].join("\n"),
  },
  {
    name: "SMUT-11-verify-without-fence",
    expectedInvariant: "PoolDeleteVerifiedRequiresFence",
    target: [
      "VerifyZeroPVCsBeforeCommit(p) ==",
      '    /\\ gitPoolState[p] = "Draining"',
      "    /\\ admissionFenceActive[p] = TRUE",
      "    /\\ ~livePoolExists[p]",
    ].join("\n"),
    replacement: [
      "VerifyZeroPVCsBeforeCommit(p) ==",
      '    /\\ gitPoolState[p] = "Draining"',
    ].join("\n"),
  },
];

export function runStorageDay2Mutations(tlaDir = process.cwd()) {
  const tlaSource = fs.readFileSync(path.join(tlaDir, "StorageDay2.tla"), "utf8");
  const cfgSource = fs.readFileSync(path.join(tlaDir, "StorageDay2.cfg"), "utf8");
  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "ark-storage-day2-mut-"));

  try {
    for (const tc of MUTATION_CASES) {
      const caseDir = path.join(tmpRoot, tc.name);
      fs.mkdirSync(caseDir, { recursive: true });
      const mutatedTla = applyExactReplacement(tlaSource, tc.target, tc.replacement, tc.name);
      fs.writeFileSync(path.join(caseDir, "StorageDay2.tla"), mutatedTla, "utf8");
      fs.writeFileSync(path.join(caseDir, "StorageDay2.cfg"), cfgSource, "utf8");
      const res = spawnSync("everystate", ["-workers", "auto", "-config", "StorageDay2.cfg", "StorageDay2.tla"], {
        cwd: caseDir,
        encoding: "utf8",
      });
      if (res.error) {
        throw res.error;
      }
      if (res.status !== 12) {
        throw new Error(
          `${tc.name}: expected exit 12, got ${res.status}\nstdout:\n${res.stdout}\nstderr:\n${res.stderr}`
        );
      }
      const combined = `${res.stdout || ""}\n${res.stderr || ""}`;
      if (!combined.includes(tc.expectedInvariant)) {
        throw new Error(
          `${tc.name}: exit 12 did not report ${tc.expectedInvariant}\noutput:\n${combined}`
        );
      }
    }
  } finally {
    fs.rmSync(tmpRoot, { recursive: true, force: true });
  }

  console.log(`ALL_STORAGE_DAY2_MUTATIONS_CAUGHT (${MUTATION_CASES.length}/${MUTATION_CASES.length} exit 12)`);
}

function parseCliArgs(argv) {
  const opts = {
    tracesDir: path.resolve(process.cwd(), "traces"),
    tlaDir: process.cwd(),
    tracesOnly: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--traces-dir") {
      if (i + 1 >= argv.length) {
        throw new Error("--traces-dir requires a value");
      }
      opts.tracesDir = path.resolve(argv[++i]);
    } else if (arg === "--tla-dir") {
      if (i + 1 >= argv.length) {
        throw new Error("--tla-dir requires a value");
      }
      opts.tlaDir = path.resolve(argv[++i]);
    } else if (arg === "--traces-only") {
      opts.tracesOnly = true;
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  return opts;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const opts = parseCliArgs(process.argv.slice(2));
  runStorageDay2Checks(opts.tracesDir);
  if (!opts.tracesOnly) {
    runStorageDay2Mutations(opts.tlaDir);
  }
}
