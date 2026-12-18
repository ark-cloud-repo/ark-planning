import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const POOLS = ["local-path", "nfs-nas", "longhorn-rwx", "ceph-rbd"];
const PHYS_DISKS = ["id_os", "id_d1", "id_d2", "id_foreign", "id_nostable"];
const VALID_WRITE_STATES = new Set([
  "Clean",
  "ExecutingPost",
  "ExecutingPatch",
  "TimedOutIndeterminatePost",
  "TimedOutIndeterminatePatch",
  "RestartedCounterReset",
]);

function loadTrace(tracesDir, name) {
  return fs
    .readFileSync(path.join(tracesDir, name), "utf8")
    .trim()
    .split(/\r?\n/)
    .filter(Boolean)
    .map((line) => JSON.parse(line));
}

function assertStorageInvariants(name, lineNum, cur, prev = null, act = "", params = []) {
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
  if (act === "VerifyFenceQuiesced" && prev) {
    const targetPool = params[0];
    if (
      prev.fenceState?.[targetPool] !== "InFlightZeroObserved" ||
      cur.quiescenceVerifiable !== true ||
      cur.fenceState?.[targetPool] !== "Quiesced" ||
      cur.pvcAdmittedInFlight?.[targetPool] !== false
    ) {
      throw new Error(`${name}:${lineNum} VerifyFenceQuiesced did not follow two-step InFlightZeroObserved pass`);
    }
  }
  for (const p of POOLS) {
    if (!VALID_WRITE_STATES.has(cur.pvcWriteState?.[p])) {
      throw new Error(`${name}:${lineNum} invalid pvcWriteState=${cur.pvcWriteState?.[p]} on ${p}`);
    }
    const inFlightExpected = cur.pvcWriteState?.[p] !== "Clean";
    if (cur.pvcAdmittedInFlight?.[p] !== inFlightExpected) {
      throw new Error(`${name}:${lineNum} pvcAdmittedInFlight/pvcWriteState mismatch on ${p}`);
    }
    if (cur.deleteVerified?.[p] === true) {
      if (
        cur.gitPoolState?.[p] !== "Draining" ||
        cur.fenceState?.[p] !== "Quiesced" ||
        cur.pvcAdmittedInFlight?.[p] !== false ||
        cur.livePoolExists?.[p] !== false ||
        cur.inFlightAllocPool === p
      ) {
        throw new Error(`${name}:${lineNum} deleteVerified invariant violated on ${p}`);
      }
    }
    if (cur.gitPoolState?.[p] === "Tombstoned") {
      if (
        cur.fenceState?.[p] !== "Quiesced" ||
        cur.livePoolExists?.[p] !== false ||
        cur.pvcAdmittedInFlight?.[p] !== false ||
        cur.pvcPending?.[p] !== false ||
        cur.pvcBound?.[p] !== false ||
        cur.inFlightAllocPool === p
      ) {
        throw new Error(`${name}:${lineNum} tombstoned pool ${p} invariant violated`);
      }
    }
    if (cur.pvcCreatedWithoutActivePool?.[p] === true || cur.admittedWithoutActivePool?.[p] === true) {
      if (!["Absent", "Creating"].includes(cur.gitPoolState?.[p]) || cur.pvcBound?.[p] !== false) {
        throw new Error(`${name}:${lineNum} orphan PVC adopted by pool ${p}`);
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
    const act = obs[i].action || "";
    const params = Array.isArray(obs[i].params) ? obs[i].params : [];
    assertStorageInvariants(name, i + 1, cur, prev, act, params);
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
      { a: "BeginCreateNfsPool", p: (_, c) => c.gitPoolState["nfs-nas"] === "Creating" },
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      {
        a: "ObserveFenceInFlightZero",
        params: ["nfs-nas"],
        p: (_, c) => c.fenceState["nfs-nas"] === "InFlightZeroObserved",
      },
      { a: "VerifyFenceQuiesced", params: ["nfs-nas"], p: (_, c) => c.fenceState["nfs-nas"] === "Quiesced" },
      { a: "VerifyZeroOrphanPVCsForCreate", params: ["nfs-nas"], p: (_, c) => c.createVerified["nfs-nas"] === true },
      {
        a: "CommitCreateNfsPoolToGit",
        p: (_, c) => c.gitPoolState["nfs-nas"] === "Active" && c.fenceState["nfs-nas"] === "Quiesced",
      },
      {
        a: "ReleaseCreateFenceAfterLiveSC",
        params: ["nfs-nas"],
        p: (_, c) => c.livePoolExists["nfs-nas"] === true && c.fenceState["nfs-nas"] === "None",
      },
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
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      { a: "ExpireFenceWaitTimer", params: ["nfs-nas"], p: (_, c) => c.fenceState["nfs-nas"] === "WaitElapsed" },
      {
        a: "ObserveFenceInFlightZero",
        params: ["nfs-nas"],
        p: (_, c) => c.fenceState["nfs-nas"] === "InFlightZeroObserved",
      },
      { a: "VerifyFenceQuiesced", params: ["nfs-nas"], p: (_, c) => c.fenceState["nfs-nas"] === "Quiesced" },
      { a: "FenceLivePoolStorageClass", params: ["nfs-nas"] },
      {
        a: "VerifyZeroPVCsBeforeCommit",
        params: ["nfs-nas"],
        p: (_, c) =>
          c.deleteVerified["nfs-nas"] === true &&
          c.fenceState["nfs-nas"] === "Quiesced" &&
          c.pvcAdmittedInFlight["nfs-nas"] === false,
      },
      {
        a: "CommitDeletePoolToGit",
        params: ["nfs-nas"],
        p: (_, c) =>
          c.gitPoolState["nfs-nas"] === "Tombstoned" &&
          c.fenceState["nfs-nas"] === "Quiesced" &&
          c.pvcAdmittedInFlight["nfs-nas"] === false,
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
      { a: "BeginCreateHciPool", params: ["longhorn-rwx"] },
      { a: "ObserveFenceInFlightZero", params: ["longhorn-rwx"] },
      { a: "VerifyFenceQuiesced", params: ["longhorn-rwx"] },
      { a: "VerifyZeroOrphanPVCsForCreate", params: ["longhorn-rwx"] },
      {
        a: "ProvisionDiskForLonghorn",
        params: ["sdb", "id_d1"],
        p: (_, c) => c.gitDiskSelector.id_d1 === "HwById",
      },
      { a: "ReleaseCreateFenceAfterLiveSC", params: ["longhorn-rwx"] },
      { a: "CompleteGuidedTalosMount", params: ["sdb", "id_d1"] },
      { a: "BeginCreateHciPool", params: ["ceph-rbd"] },
      { a: "ObserveFenceInFlightZero", params: ["ceph-rbd"] },
      { a: "VerifyFenceQuiesced", params: ["ceph-rbd"] },
      { a: "VerifyZeroOrphanPVCsForCreate", params: ["ceph-rbd"] },
      {
        a: "ProvisionDiskForRookCeph",
        params: ["sdc", "id_d2"],
        p: (_, c) => c.gitDiskSelector.id_d2 === "HwById",
      },
      { a: "ReleaseCreateFenceAfterLiveSC", params: ["ceph-rbd"] },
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
      { a: "SetQuiescenceVerifiable", params: [false], p: (_, c) => c.quiescenceVerifiable === false },
      { a: "SetQuiescenceVerifiable", params: [true], p: (_, c) => c.quiescenceVerifiable === true },
      { a: "BeginCreateHciPool", params: ["longhorn-rwx"] },
      { a: "ObserveFenceInFlightZero", params: ["longhorn-rwx"] },
      { a: "VerifyFenceQuiesced", params: ["longhorn-rwx"] },
      { a: "VerifyZeroOrphanPVCsForCreate", params: ["longhorn-rwx"] },
      { a: "ProvisionDiskForLonghorn", params: ["sdb", "id_d1"] },
      { a: "ReleaseCreateFenceAfterLiveSC", params: ["longhorn-rwx"] },
      { a: "BeginCreateHciPool", params: ["ceph-rbd"] },
      { a: "ObserveFenceInFlightZero", params: ["ceph-rbd"] },
      { a: "VerifyFenceQuiesced", params: ["ceph-rbd"] },
      { a: "VerifyZeroOrphanPVCsForCreate", params: ["ceph-rbd"] },
      { a: "ProvisionDiskForRookCeph", params: ["sdc", "id_d2"] },
      { a: "ReleaseCreateFenceAfterLiveSC", params: ["ceph-rbd"] },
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
        a: "AdmitExternalPVC",
        params: ["nfs-nas", "ApplyPatch"],
        p: (_, c) =>
          c.admittedWithoutActivePool["nfs-nas"] === true && c.pvcWriteState["nfs-nas"] === "ExecutingPatch",
      },
      {
        a: "PersistAdmittedPVC",
        params: ["nfs-nas"],
        p: (_, c) => c.pvcCreatedWithoutActivePool["nfs-nas"] === true,
      },
      { a: "CleanupExternalPendingPVC", params: ["nfs-nas"] },
      { a: "BeginCreateNfsPool" },
      { a: "ObserveFenceInFlightZero", params: ["nfs-nas"] },
      { a: "VerifyFenceQuiesced", params: ["nfs-nas"] },
      { a: "VerifyZeroOrphanPVCsForCreate", params: ["nfs-nas"] },
      { a: "CommitCreateNfsPoolToGit" },
      { a: "ReleaseCreateFenceAfterLiveSC", params: ["nfs-nas"] },
      { a: "BeginDrainPool", params: ["nfs-nas"] },
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      {
        a: "AdmitExternalPVC",
        params: ["nfs-nas", "ApplyPatch"],
        p: (_, c) =>
          c.pvcAdmittedInFlight["nfs-nas"] === true && c.pvcWriteState["nfs-nas"] === "ExecutingPatch",
      },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      {
        a: "ExpireFenceWaitTimer",
        params: ["nfs-nas"],
        p: (_, c) => c.fenceState["nfs-nas"] === "WaitElapsed" && c.pvcAdmittedInFlight["nfs-nas"] === true,
      },
      {
        a: "AbortDrainPool",
        params: ["nfs-nas"],
        p: (_, c) =>
          c.gitPoolState["nfs-nas"] === "Active" &&
          c.fenceState["nfs-nas"] === "None" &&
          c.pvcAdmittedInFlight["nfs-nas"] === true,
      },
      {
        a: "PersistAdmittedPVC",
        params: ["nfs-nas"],
        p: (_, c) => c.pvcPending["nfs-nas"] === true,
      },
      { a: "CleanupExternalPendingPVC", params: ["nfs-nas"] },
      { a: "BeginDrainPool", params: ["nfs-nas"] },
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      { a: "ObserveFenceInFlightZero", params: ["nfs-nas"] },
      {
        a: "VerifyFenceQuiesced",
        params: ["nfs-nas"],
        p: (_, c) => c.fenceState["nfs-nas"] === "Quiesced",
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
      fenceState: {
        "ceph-rbd": "None",
        "local-path": "None",
        "longhorn-rwx": "None",
        "nfs-nas": "Quiesced",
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
      { a: "BeginCreateHciPool", params: ["ceph-rbd"] },
      { a: "ObserveFenceInFlightZero", params: ["ceph-rbd"] },
      { a: "VerifyFenceQuiesced", params: ["ceph-rbd"] },
      { a: "VerifyZeroOrphanPVCsForCreate", params: ["ceph-rbd"] },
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
      { a: "ReleaseCreateFenceAfterLiveSC", params: ["ceph-rbd"] },
      { a: "CompleteBackendActivation", params: ["rook-ceph"] },
      {
        a: "ReconcileStorageClusters",
        p: (_, c) =>
          c.diskClaimPhase.id_d1 === "Degraded" &&
          c.physDiskState.id_foreign === "ForeignData" &&
          c.cephClusterDevices.length === 0,
      },
      { a: "BeginCreateHciPool", params: ["longhorn-rwx"] },
      { a: "ObserveFenceInFlightZero", params: ["longhorn-rwx"] },
      { a: "VerifyFenceQuiesced", params: ["longhorn-rwx"] },
      { a: "VerifyZeroOrphanPVCsForCreate", params: ["longhorn-rwx"] },
      { a: "ProvisionDiskForLonghorn", params: ["sdc", "id_d2"] },
      { a: "ReleaseCreateFenceAfterLiveSC", params: ["longhorn-rwx"] },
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

  checkStorageTrace(
    tracesDir,
    "storage_06_create_pool_prefence_orphan_abort_and_live_sc_release.ndjson",
    [
      { a: "BeginCreateNfsPool", p: (_, c) => c.gitPoolState["nfs-nas"] === "Creating" },
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      {
        a: "AdmitExternalPVC",
        params: ["nfs-nas", "ApplyPatch"],
        p: (_, c) =>
          c.admittedWithoutActivePool["nfs-nas"] === true && c.pvcWriteState["nfs-nas"] === "ExecutingPatch",
      },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      {
        a: "ExpireFenceWaitTimer",
        params: ["nfs-nas"],
        p: (_, c) => c.fenceState["nfs-nas"] === "WaitElapsed" && c.pvcAdmittedInFlight["nfs-nas"] === true,
      },
      {
        a: "TimeoutAdmittedPVCIndeterminate",
        params: ["nfs-nas"],
        p: (_, c) => c.pvcWriteState["nfs-nas"] === "TimedOutIndeterminatePatch",
      },
      {
        a: "ObserveFenceInFlightZero",
        params: ["nfs-nas"],
        p: (_, c) =>
          c.fenceState["nfs-nas"] === "InFlightZeroObserved" &&
          c.pvcWriteState["nfs-nas"] === "TimedOutIndeterminatePatch",
      },
      {
        a: "AbortCreateNfsPool",
        p: (_, c) =>
          c.gitPoolState["nfs-nas"] === "Absent" &&
          c.fenceState["nfs-nas"] === "None" &&
          c.pvcAdmittedInFlight["nfs-nas"] === true,
      },
      { a: "PersistAdmittedPVC", params: ["nfs-nas"], p: (_, c) => c.pvcPending["nfs-nas"] === true },
      { a: "CleanupExternalPendingPVC", params: ["nfs-nas"] },
      { a: "BeginCreateNfsPool" },
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      { a: "AdmitExternalPVC", params: ["nfs-nas", "CreatePost"] },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      { a: "TimeoutAdmittedPVCIndeterminate", params: ["nfs-nas"] },
      { a: "ObserveFenceInFlightZero", params: ["nfs-nas"] },
      {
        a: "RestartApiServerResetCounters",
        params: ["nfs-nas"],
        p: (_, c) =>
          c.quiescenceVerifiable === false && c.pvcWriteState["nfs-nas"] === "RestartedCounterReset",
      },
      { a: "AbortCreateNfsPool", p: (_, c) => c.gitPoolState["nfs-nas"] === "Absent" },
      { a: "ResolveDroppedIndeterminatePVC", params: ["nfs-nas"] },
      { a: "SetQuiescenceVerifiable", params: [true] },
      { a: "BeginCreateNfsPool" },
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      { a: "AdmitExternalPVC", params: ["nfs-nas", "ApplyPatch"] },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      { a: "FailAdmittedPVC", params: ["nfs-nas"], p: (_, c) => c.pvcAdmittedInFlight["nfs-nas"] === false },
      {
        a: "ObserveFenceInFlightZero",
        params: ["nfs-nas"],
        p: (_, c) => c.fenceState["nfs-nas"] === "InFlightZeroObserved",
      },
      { a: "VerifyFenceQuiesced", params: ["nfs-nas"], p: (_, c) => c.fenceState["nfs-nas"] === "Quiesced" },
      { a: "VerifyZeroOrphanPVCsForCreate", params: ["nfs-nas"], p: (_, c) => c.createVerified["nfs-nas"] === true },
      {
        a: "CommitCreateNfsPoolToGit",
        p: (_, c) =>
          c.gitPoolState["nfs-nas"] === "Active" &&
          c.livePoolExists["nfs-nas"] === false &&
          c.fenceState["nfs-nas"] === "Quiesced",
      },
      {
        a: "ReconcileStorageInfra",
        p: (_, c) => c.livePoolExists["nfs-nas"] === true && c.fenceState["nfs-nas"] === "Quiesced",
      },
      {
        a: "ReleaseCreateFenceAfterLiveSC",
        params: ["nfs-nas"],
        p: (_, c) => c.fenceState["nfs-nas"] === "None",
      },
      { a: "StartArkAllocation", params: ["nfs-nas"] },
      { a: "CompleteArkAllocation", params: ["nfs-nas"] },
    ],
    [],
    {
      inFlightAllocPool: "None",
    }
  );

  checkStorageTrace(
    tracesDir,
    "storage_07_drain_prefence_inflight_persist_abort_and_quiesced_tombstone.ndjson",
    [
      { a: "BeginCreateNfsPool" },
      { a: "ObserveFenceInFlightZero", params: ["nfs-nas"] },
      { a: "VerifyFenceQuiesced", params: ["nfs-nas"] },
      { a: "CommitCreateNfsPoolToGit" },
      { a: "ReleaseCreateFenceAfterLiveSC", params: ["nfs-nas"] },
      {
        a: "AdmitExternalPVC",
        params: ["nfs-nas", "ApplyPatch"],
        p: (_, c) =>
          c.pvcAdmittedInFlight["nfs-nas"] === true && c.pvcWriteState["nfs-nas"] === "ExecutingPatch",
      },
      { a: "BeginDrainPool", params: ["nfs-nas"], p: (_, c) => c.pvcAdmittedInFlight["nfs-nas"] === true },
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      {
        a: "ExpireFenceWaitTimer",
        params: ["nfs-nas"],
        p: (_, c) => c.fenceState["nfs-nas"] === "WaitElapsed" && c.pvcAdmittedInFlight["nfs-nas"] === true,
      },
      {
        a: "TimeoutAdmittedPVCIndeterminate",
        params: ["nfs-nas"],
        p: (_, c) => c.pvcWriteState["nfs-nas"] === "TimedOutIndeterminatePatch",
      },
      {
        a: "ObserveFenceInFlightZero",
        params: ["nfs-nas"],
        p: (_, c) =>
          c.fenceState["nfs-nas"] === "InFlightZeroObserved" &&
          c.pvcWriteState["nfs-nas"] === "TimedOutIndeterminatePatch",
      },
      {
        a: "AbortDrainPool",
        params: ["nfs-nas"],
        p: (_, c) =>
          c.gitPoolState["nfs-nas"] === "Active" &&
          c.fenceState["nfs-nas"] === "None" &&
          c.pvcAdmittedInFlight["nfs-nas"] === true,
      },
      {
        a: "PersistAdmittedPVC",
        params: ["nfs-nas"],
        p: (_, c) => c.pvcPending["nfs-nas"] === true,
      },
      { a: "ReconcileStorageInfra", p: (_, c) => c.livePoolExists["nfs-nas"] === true },
      { a: "BindExternalPendingPVC", params: ["nfs-nas"], p: (_, c) => c.pvcBound["nfs-nas"] === true },
      { a: "DeleteTenantPVC", params: ["nfs-nas"] },
      { a: "AdmitExternalPVC", params: ["nfs-nas", "CreatePost"] },
      { a: "BeginDrainPool", params: ["nfs-nas"] },
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      { a: "TimeoutAdmittedPVCIndeterminate", params: ["nfs-nas"] },
      { a: "ObserveFenceInFlightZero", params: ["nfs-nas"] },
      { a: "AbortDrainPool", params: ["nfs-nas"] },
      {
        a: "ResolveDroppedIndeterminatePVC",
        params: ["nfs-nas"],
        p: (_, c) => c.pvcAdmittedInFlight["nfs-nas"] === false && c.pvcWriteState["nfs-nas"] === "Clean",
      },
      { a: "AdmitExternalPVC", params: ["nfs-nas", "ApplyPatch"] },
      { a: "BeginDrainPool", params: ["nfs-nas"] },
      { a: "PropagateFencePartial", params: ["nfs-nas"] },
      { a: "ConfirmAllApiServersEnforced", params: ["nfs-nas"] },
      { a: "FailAdmittedPVC", params: ["nfs-nas"] },
      { a: "ObserveFenceInFlightZero", params: ["nfs-nas"] },
      { a: "VerifyFenceQuiesced", params: ["nfs-nas"] },
      { a: "FenceLivePoolStorageClass", params: ["nfs-nas"] },
      { a: "VerifyZeroPVCsBeforeCommit", params: ["nfs-nas"] },
      {
        a: "CommitDeletePoolToGit",
        params: ["nfs-nas"],
        p: (_, c) =>
          c.gitPoolState["nfs-nas"] === "Tombstoned" &&
          c.fenceState["nfs-nas"] === "Quiesced" &&
          c.pvcAdmittedInFlight["nfs-nas"] === false,
      },
      { a: "ReconcileStorageInfra" },
    ],
    [],
    {
      infraSynced: true,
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

const TWO_STEP_SCRAPE_BLOCK = [
  "ObserveFenceInFlightZero(p) ==",
  "    /\\ quiescenceVerifiable = TRUE",
  '    /\\ gitPoolState[p] \\in {"Creating", "Draining"}',
  '    /\\ fenceState[p] \\in {"AllEnforced", "WaitElapsed"}',
  "    /\\ ~ApiServerPvcHandlerExecuting(p)",
  '    /\\ fenceState\' = [fenceState EXCEPT ![p] = "InFlightZeroObserved"]',
  "    /\\ UNCHANGED <<",
  "        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,",
  "        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,",
  "        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,",
  "        liveDefaultPools, createVerified, deleteVerified, pvcAdmittedInFlight,",
  "        pvcWriteState, admittedWithoutActivePool, pvcPending,",
  "        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,",
  "        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,",
  "        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,",
  "        cephReplicaSize, infraSynced, clustersSynced",
  "       >>",
  "",
  "\\* Step 3b-2 (Two-Step /metrics Scrape Pass 2 — Separate Follow-Up Scrape Strictly After Pass 1, r2 #1 & #2):",
  "\\* Strictly AFTER Pass 1 (\"InFlightZeroObserved\") completed across all apiservers, ark-control-plane",
  "\\* performs a SEPARATE follow-up /metrics scrape on EVERY kube-apiserver endpoint and transitions to",
  "\\* \"Quiesced\" ONLY when:",
  "\\*   (1) quiescenceVerifiable = TRUE (process_start_time_seconds & pod UID/RestartCount unchanged),",
  "\\*   (2) ~ApiServerPvcWriteIndeterminate(p) (cumulative POST/PATCH/APPLY error & timeout counters == 0).",
  "\\* Notice neither Pass 1 nor Pass 2 ever reads etcd's internal pvcAdmittedInFlight[p] ghost state!",
  "VerifyFenceQuiesced(p) ==",
  "    /\\ quiescenceVerifiable = TRUE",
  '    /\\ gitPoolState[p] \\in {"Creating", "Draining"}',
  '    /\\ fenceState[p] = "InFlightZeroObserved"',
  "    /\\ ~ApiServerPvcWriteIndeterminate(p)",
].join("\n");

function buildMutatedTwoStepBlock(pass1Guard, pass2Guard, keepContinuity = true) {
  return [
    "ObserveFenceInFlightZero(p) ==",
    "    /\\ quiescenceVerifiable = TRUE",
    '    /\\ gitPoolState[p] \\in {"Creating", "Draining"}',
    '    /\\ fenceState[p] \\in {"AllEnforced", "WaitElapsed"}',
    `    /\\ ${pass1Guard}`,
    '    /\\ fenceState\' = [fenceState EXCEPT ![p] = "InFlightZeroObserved"]',
    "    /\\ UNCHANGED <<",
    "        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,",
    "        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,",
    "        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,",
    "        liveDefaultPools, createVerified, deleteVerified, pvcAdmittedInFlight,",
    "        pvcWriteState, admittedWithoutActivePool, pvcPending,",
    "        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,",
    "        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,",
    "        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,",
    "        cephReplicaSize, infraSynced, clustersSynced",
    "       >>",
    "",
    "VerifyFenceQuiesced(p) ==",
    ...(keepContinuity ? ["    /\\ quiescenceVerifiable = TRUE"] : []),
    '    /\\ gitPoolState[p] \\in {"Creating", "Draining"}',
    '    /\\ fenceState[p] = "InFlightZeroObserved"',
    `    /\\ ${pass2Guard}`,
  ].join("\n");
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
    target: [
      "AdmitExternalPVC(p, verb) ==",
      "    /\\ verb \\in PvcRequestVerbs",
      "    /\\ ExternalPvcRaceTarget(p)",
      "    /\\ ~FenceEnforcedEverywhere(p)",
    ].join("\n"),
    replacement: [
      "AdmitExternalPVC(p, verb) ==",
      "    /\\ verb \\in PvcRequestVerbs",
      "    /\\ ExternalPvcRaceTarget(p)",
      '    /\\ gitPoolState[p] # "Tombstoned"',
    ].join("\n"),
  },
  {
    name: "SMUT-4a-drop-tombstone-fence",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: [
      "CommitDeletePoolToGit(p) ==",
      '    /\\ gitPoolState[p] = "Draining"',
      "    /\\ deleteVerified[p] = TRUE",
      "    /\\ DrainFenceReadyForFinalCheck(p)",
      "    /\\ ~livePoolExists[p]",
      '    /\\ gitPoolState\' = [gitPoolState EXCEPT ![p] = "Tombstoned"]',
      "    /\\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]",
      "    /\\ infraSynced' = FALSE",
      "    /\\ UNCHANGED <<",
      "        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,",
      "        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,",
      "        crdInstalled, livePoolExists, gitDefaultPool, liveDefaultPools,",
      "        fenceState, createVerified, pvcAdmittedInFlight, pvcWriteState,",
    ].join("\n"),
    replacement: [
      "CommitDeletePoolToGit(p) ==",
      '    /\\ gitPoolState[p] = "Draining"',
      "    /\\ deleteVerified[p] = TRUE",
      "    /\\ DrainFenceReadyForFinalCheck(p)",
      "    /\\ ~livePoolExists[p]",
      '    /\\ gitPoolState\' = [gitPoolState EXCEPT ![p] = "Tombstoned"]',
      '    /\\ fenceState\' = [fenceState EXCEPT ![p] = "None"]',
      "    /\\ deleteVerified' = [deleteVerified EXCEPT ![p] = FALSE]",
      "    /\\ infraSynced' = FALSE",
      "    /\\ UNCHANGED <<",
      "        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,",
      "        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,",
      "        crdInstalled, livePoolExists, gitDefaultPool, liveDefaultPools,",
      "        createVerified, pvcAdmittedInFlight, pvcWriteState,",
    ].join("\n"),
  },
  {
    name: "SMUT-4b-reuse-tombstoned-or-orphan-pool",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: [
      "VerifyZeroOrphanPVCsForCreate(p) ==",
      '    /\\ gitPoolState[p] = "Creating"',
      "    /\\ CreateFenceReadyForFinalCheck(p)",
      "    /\\ ~livePoolExists[p]",
      "    /\\ ~createVerified[p]",
      "    /\\ ~pvcPending[p]",
      "    /\\ ~pvcBound[p]",
    ].join("\n"),
    replacement: [
      "VerifyZeroOrphanPVCsForCreate(p) ==",
      '    /\\ gitPoolState[p] = "Creating"',
      "    /\\ CreateFenceReadyForFinalCheck(p)",
      "    /\\ ~livePoolExists[p]",
      "    /\\ ~createVerified[p]",
      "    /\\ ~pvcBound[p]",
    ].join("\n"),
  },
  {
    name: "SMUT-11-verify-without-quiesced-fence",
    expectedInvariant: "PoolDeleteVerifiedRequiresFence",
    target: [
      "VerifyZeroPVCsBeforeCommit(p) ==",
      '    /\\ gitPoolState[p] = "Draining"',
      "    /\\ DrainFenceReadyForFinalCheck(p)",
      "    /\\ ~livePoolExists[p]",
    ].join("\n"),
    replacement: [
      "VerifyZeroPVCsBeforeCommit(p) ==",
      '    /\\ gitPoolState[p] = "Draining"',
      "    /\\ FenceInstalled(p)",
    ].join("\n"),
  },
  {
    name: "SMUT-12-create-pool-without-prefence",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: [
      "VerifyZeroOrphanPVCsForCreate(p) ==",
      '    /\\ gitPoolState[p] = "Creating"',
      "    /\\ CreateFenceReadyForFinalCheck(p)",
      "    /\\ ~livePoolExists[p]",
      "    /\\ ~createVerified[p]",
      "    /\\ ~pvcPending[p]",
      "    /\\ ~pvcBound[p]",
      "    /\\ createVerified' = [createVerified EXCEPT ![p] = TRUE]",
      "    /\\ UNCHANGED <<",
      "        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,",
      "        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,",
      "        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,",
      "        liveDefaultPools, fenceState, deleteVerified, pvcAdmittedInFlight,",
      "        pvcWriteState, admittedWithoutActivePool, pvcPending,",
      "        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,",
      "        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,",
      "        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,",
      "        cephReplicaSize, infraSynced, clustersSynced",
      "       >>",
      "",
      "CommitCreateNfsPoolToGit ==",
      '    /\\ gitPoolState["nfs-nas"] = "Creating"',
      '    /\\ createVerified["nfs-nas"] = TRUE',
      '    /\\ CreateFenceReadyForFinalCheck("nfs-nas")',
    ].join("\n"),
    replacement: [
      "VerifyZeroOrphanPVCsForCreate(p) ==",
      '    /\\ gitPoolState[p] \\in {"Absent", "Creating"}',
      "    /\\ ~livePoolExists[p]",
      "    /\\ ~createVerified[p]",
      "    /\\ ~pvcPending[p]",
      "    /\\ ~pvcBound[p]",
      "    /\\ createVerified' = [createVerified EXCEPT ![p] = TRUE]",
      "    /\\ UNCHANGED <<",
      "        singleNodeCluster, talosApiConfigured, quiescenceVerifiable, probeOnline,",
      "        cachedReportAuthor, sysPvcBound, gitBackendEnabled, liveBackendState,",
      "        crdInstalled, gitPoolState, livePoolExists, gitDefaultPool,",
      "        liveDefaultPools, fenceState, deleteVerified, pvcAdmittedInFlight,",
      "        pvcWriteState, admittedWithoutActivePool, pvcPending,",
      "        pvcCreatedWithoutActivePool, pvcBound, inFlightAllocPool, arkAllocClass,",
      "        liveSlotDisk, cachedSlotDisk, physDiskState, gitDiskClaim,",
      "        gitDiskSelector, diskClaimPhase, cephClusterApplied, cephClusterDevices,",
      "        cephReplicaSize, infraSynced, clustersSynced",
      "       >>",
      "",
      "CommitCreateNfsPoolToGit ==",
      '    /\\ gitPoolState["nfs-nas"] \\in {"Absent", "Creating"}',
      '    /\\ createVerified["nfs-nas"] = TRUE',
    ].join("\n"),
  },
  {
    name: "SMUT-13a-create-timer-expiry-assumes-inflight-complete",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: [
      "VerifyFenceQuiesced(p) ==",
      "    /\\ quiescenceVerifiable = TRUE",
      '    /\\ gitPoolState[p] \\in {"Creating", "Draining"}',
      '    /\\ fenceState[p] = "InFlightZeroObserved"',
      "    /\\ ~ApiServerPvcWriteIndeterminate(p)",
    ].join("\n"),
    replacement: [
      "VerifyFenceQuiesced(p) ==",
      "    /\\ quiescenceVerifiable = TRUE",
      '    /\\ gitPoolState[p] \\in {"Creating", "Draining"}',
      '    /\\ ((gitPoolState[p] = "Creating" /\\ fenceState[p] = "WaitElapsed")',
      '        \\/ (fenceState[p] = "InFlightZeroObserved" /\\ ~ApiServerPvcWriteIndeterminate(p)))',
    ].join("\n"),
  },
  {
    name: "SMUT-13b-drain-timer-expiry-assumes-inflight-complete",
    expectedInvariant: "PoolDeleteVerifiedRequiresFence",
    target: [
      "VerifyFenceQuiesced(p) ==",
      "    /\\ quiescenceVerifiable = TRUE",
      '    /\\ gitPoolState[p] \\in {"Creating", "Draining"}',
      '    /\\ fenceState[p] = "InFlightZeroObserved"',
      "    /\\ ~ApiServerPvcWriteIndeterminate(p)",
    ].join("\n"),
    replacement: [
      "VerifyFenceQuiesced(p) ==",
      "    /\\ quiescenceVerifiable = TRUE",
      '    /\\ gitPoolState[p] \\in {"Creating", "Draining"}',
      '    /\\ ((gitPoolState[p] = "Draining" /\\ fenceState[p] = "WaitElapsed")',
      '        \\/ (fenceState[p] = "InFlightZeroObserved" /\\ ~ApiServerPvcWriteIndeterminate(p)))',
    ].join("\n"),
  },
  {
    name: "SMUT-13c-timeout-indeterminate-etcd-write-ignored",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: [
      '    /\\ fenceState[p] = "InFlightZeroObserved"',
      "    /\\ ~ApiServerPvcWriteIndeterminate(p)",
    ].join("\n"),
    replacement: '    /\\ fenceState[p] = "InFlightZeroObserved"',
  },
  {
    name: "SMUT-14-partial-apiserver-propagation",
    expectedInvariant: "PoolDeleteVerifiedRequiresFence",
    target: "DrainFenceReadyForFinalCheck(p) == FenceQuiesced(p)",
    replacement:
      'DrainFenceReadyForFinalCheck(p) == (fenceState[p] \\in {"Partial", "Quiesced"} /\\ ~pvcAdmittedInFlight[p])',
  },
  {
    name: "SMUT-15a-create-patch-ssa-missed-observation",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: TWO_STEP_SCRAPE_BLOCK,
    replacement: buildMutatedTwoStepBlock(
      '(IF gitPoolState[p] = "Creating" THEN ~ApiServerPostPvcHandlerExecuting(p) ELSE ~ApiServerPvcHandlerExecuting(p))',
      '(IF gitPoolState[p] = "Creating" THEN ~ApiServerPostPvcWriteIndeterminate(p) ELSE ~ApiServerPvcWriteIndeterminate(p))'
    ),
  },
  {
    name: "SMUT-15b-drain-patch-ssa-missed-observation",
    expectedInvariant: "PoolDeleteVerifiedRequiresFence",
    target: TWO_STEP_SCRAPE_BLOCK,
    replacement: buildMutatedTwoStepBlock(
      '(IF gitPoolState[p] = "Draining" THEN ~ApiServerPostPvcHandlerExecuting(p) ELSE ~ApiServerPvcHandlerExecuting(p))',
      '(IF gitPoolState[p] = "Draining" THEN ~ApiServerPostPvcWriteIndeterminate(p) ELSE ~ApiServerPvcWriteIndeterminate(p))'
    ),
  },
  {
    name: "SMUT-16a-create-gather-between-reads-timeout",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: TWO_STEP_SCRAPE_BLOCK,
    replacement: buildMutatedTwoStepBlock(
      '(IF gitPoolState[p] = "Creating" THEN ~ApiServerPvcWriteIndeterminate(p) ELSE ~ApiServerPvcHandlerExecuting(p))',
      '(IF gitPoolState[p] = "Creating" THEN ~ApiServerPvcHandlerExecuting(p) ELSE ~ApiServerPvcWriteIndeterminate(p))'
    ),
  },
  {
    name: "SMUT-16b-drain-gather-between-reads-timeout",
    expectedInvariant: "PoolDeleteVerifiedRequiresFence",
    target: TWO_STEP_SCRAPE_BLOCK,
    replacement: buildMutatedTwoStepBlock(
      '(IF gitPoolState[p] = "Draining" THEN ~ApiServerPvcWriteIndeterminate(p) ELSE ~ApiServerPvcHandlerExecuting(p))',
      '(IF gitPoolState[p] = "Draining" THEN ~ApiServerPvcHandlerExecuting(p) ELSE ~ApiServerPvcWriteIndeterminate(p))'
    ),
  },
  {
    name: "SMUT-16c-followup-scrape-skips-process-continuity",
    expectedInvariant: "NoPendingOrBoundPVCOnTombstonedPool",
    target: TWO_STEP_SCRAPE_BLOCK,
    replacement: buildMutatedTwoStepBlock(
      "~ApiServerPvcHandlerExecuting(p)",
      "~ApiServerPvcWriteIndeterminate(p)",
      false
    ),
  },
];

export function runStorageDay2Mutations(tlaDir = process.cwd(), cfgFile = "StorageDay2.cfg") {
  const tlaSource = fs.readFileSync(path.join(tlaDir, "StorageDay2.tla"), "utf8");
  const cfgSource = fs.readFileSync(path.join(tlaDir, cfgFile), "utf8");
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
    cfgFile: "StorageDay2.cfg",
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
    } else if (arg === "--cfg-file") {
      if (i + 1 >= argv.length) {
        throw new Error("--cfg-file requires a value");
      }
      opts.cfgFile = argv[++i];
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
    runStorageDay2Mutations(opts.tlaDir, opts.cfgFile);
  }
}
