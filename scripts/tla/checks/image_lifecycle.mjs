import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const IMAGES = ["img1", "img2"];
const VMS = ["vm1", "vm2"];

function loadTrace(tracesDir, name) {
  return fs
    .readFileSync(path.join(tracesDir, name), "utf8")
    .trim()
    .split(/\r?\n/)
    .filter(Boolean)
    .map((line) => JSON.parse(line));
}

function assertImageInvariants(name, lineNum, cur) {
  for (const img of IMAGES) {
    if (["Deleting", "Absent"].includes(cur.imgStatus?.[img])) {
      if (cur.activeClones?.[img] !== 0) {
        throw new Error(`${name}:${lineNum} ${img} deleted with activeClones=${cur.activeClones?.[img]}`);
      }
      for (const vm of VMS) {
        if (cur.cloneReserved?.[vm] === img) {
          throw new Error(`${name}:${lineNum} ${img} deleted with cloneReserved[${vm}]=${img}`);
        }
        if (cur.vmGitImage?.[vm] === img) {
          throw new Error(`${name}:${lineNum} ${img} deleted with vmGitImage[${vm}]=${img}`);
        }
        if (cur.vmLiveImage?.[vm] === img) {
          throw new Error(`${name}:${lineNum} ${img} deleted with vmLiveImage[${vm}]=${img}`);
        }
      }
    }
    if (cur.deleteStartedRecovering?.[img] === true) {
      throw new Error(`${name}:${lineNum} deleteStartedRecovering[${img}]=true`);
    }
  }
}

function checkImageTrace(tracesDir, name, steps, forbidden = [], wantFinal = null) {
  const obs = loadTrace(tracesDir, name);
  let idx = 0;
  for (let i = 0; i < obs.length; i++) {
    const cur = obs[i].state;
    const prev = i > 0 ? obs[i - 1].state : null;
    assertImageInvariants(name, i + 1, cur);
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

export function runImageLifecycleChecks(tracesDir = path.resolve(process.cwd(), "traces")) {
  checkImageTrace(
    tracesDir,
    "image_01_upload_stream_and_vm_clone.ndjson",
    [
      { a: "InitImageUpload", params: ["img1", "s1"] },
      { a: "UploadImageChunk", params: ["img1", "s1", 0] },
      { a: "UploadImageChunk", params: ["img1", "s1", 1] },
      { a: "CompleteImageUpload", params: ["img1", "s1", 2], p: (_, c) => c.imgStatus.img1 === "Ready" },
      { a: "ReserveClone", params: ["vm1", "img1"], p: (_, c) => c.cloneReserved.vm1 === "img1" },
      { a: "PrepareCloudInitSecret", params: ["vm1", "v1"] },
      {
        a: "CommitVmCloudInit",
        params: ["vm1", "img1", "ApprovedController"],
        p: (_, c) => c.cloneReserved.vm1 === "None" && c.vmGitImage.vm1 === "img1" && c.vmPhase.vm1 === "Committed",
      },
      {
        a: "StartLiveVmClone",
        params: ["vm1", "ApprovedController"],
        p: (_, c) => c.vmLiveImage.vm1 === "img1" && c.vmPhase.vm1 === "Cloning" && c.activeClones.img1 === 1,
      },
      {
        a: "FinishVmClone",
        params: ["vm1"],
        p: (_, c) => c.vmPhase.vm1 === "Running" && c.activeClones.img1 === 0,
      },
      { a: "PrepareCloudInitSecret", params: ["vm1", "v2"] },
      { a: "FailVmCloudInitCommit", params: ["vm1"] },
      { a: "GcUnreferencedCloudInitSecret", params: ["vm1", "v2"] },
    ],
    [{ a: "BeginDeleteImage" }],
    {
      vmPhase: { vm1: "Running", vm2: "Absent" },
      vmGitImage: { vm1: "img1", vm2: "None" },
      vmLiveImage: { vm1: "img1", vm2: "None" },
      vmLiveSecretRef: { vm1: "v1", vm2: "None" },
    }
  );

  checkImageTrace(
    tracesDir,
    "image_02_disconnect_cleanup_and_oci_launch.ndjson",
    [
      { a: "InitImageUpload", params: ["img1", "s1"] },
      { a: "UploadImageChunk", params: ["img1", "s1", 0] },
      { a: "AbortImageUpload", params: ["img1"], p: (_, c) => c.imgStatus.img1 === "Failed" && !c.dvExists.img1 },
      { a: "BeginDeleteImage", params: ["img1"] },
      { a: "FinalizeDeleteImage", params: ["img1"], p: (_, c) => c.imgStatus.img1 === "Absent" },
      { a: "RegisterOciImage", params: ["img2"], p: (_, c) => c.imgStatus.img2 === "Ready" },
      { a: "ReserveClone", params: ["vm2", "img2"] },
      {
        a: "LaunchVmWithoutCloudInit",
        params: ["vm2", "img2", "ApprovedController"],
        p: (_, c) => c.vmPhase.vm2 === "Running" && c.vmGitImage.vm2 === "img2" && c.vmLiveImage.vm2 === "img2",
      },
    ],
    [],
    {
      imgStatus: { img1: "Absent", img2: "Ready" },
      vmPhase: { vm1: "Absent", vm2: "Running" },
    }
  );

  checkImageTrace(
    tracesDir,
    "image_03_lan_url_import_and_safe_delete.ndjson",
    [
      { a: "CreateImageFromUrl", params: ["img1", "PublicHTTPS"] },
      { a: "ConnectOrRedirectUrlHop", params: ["img1", "PublicHTTPS"] },
      { a: "ConnectOrRedirectUrlHop", params: ["img1", "PrivateLAN"] },
      { a: "CompleteUrlImport", params: ["img1"] },
      { a: "ReserveClone", params: ["vm1", "img1"] },
      { a: "PrepareCloudInitSecret", params: ["vm1", "v1"] },
      { a: "CommitVmCloudInit", params: ["vm1", "img1", "ApprovedController"] },
      { a: "StartLiveVmClone", params: ["vm1", "ApprovedController"] },
      { a: "FinishVmClone", params: ["vm1"] },
      { a: "PrepareCloudInitSecret", params: ["vm1", "v2"] },
      { a: "CommitVmCloudInit", params: ["vm1", "img1", "ApprovedController"] },
      { a: "SyncVmLiveCloudInit", params: ["vm1"] },
      { a: "GcUnreferencedCloudInitSecret", params: ["vm1", "v1"] },
      {
        a: "DeleteVmFromGit",
        params: ["vm1"],
        p: (_, c) => c.vmGitImage.vm1 === "None" && c.vmLiveImage.vm1 === "img1",
      },
      {
        a: "PruneLiveVm",
        params: ["vm1"],
        p: (_, c) => c.vmPhase.vm1 === "Absent" && c.vmLiveImage.vm1 === "None",
      },
      { a: "BeginDeleteImage", params: ["img1"], p: (p) => p.vmGitImage.vm1 === "None" && p.vmLiveImage.vm1 === "None" },
      { a: "FinalizeDeleteImage", params: ["img1"], p: (_, c) => c.imgStatus.img1 === "Absent" },
    ],
    [],
    {
      imgStatus: { img1: "Absent", img2: "Absent" },
      vmPhase: { vm1: "Absent", vm2: "Absent" },
      vmGitImage: { vm1: "None", vm2: "None" },
      vmLiveImage: { vm1: "None", vm2: "None" },
    }
  );

  checkImageTrace(
    tracesDir,
    "image_04_clone_reservation_restart_recovery_and_ref_handoff.ndjson",
    [
      { a: "CompleteImageUpload", params: ["img1", "s1", 2] },
      { a: "ReserveClone", params: ["vm1", "img1"] },
      { a: "PrepareCloudInitSecret", params: ["vm1", "v1"] },
      {
        a: "CommitVmCloudInit",
        params: ["vm1", "img1", "ApprovedController"],
        p: (_, c) => c.cloneReserved.vm1 === "None" && c.vmGitImage.vm1 === "img1" && c.vmPhase.vm1 === "Committed",
      },
      { a: "RestartControlPlane", params: [], p: (_, c) => c.ctrlRecovering === true },
      { a: "CompleteRestartRecovery", params: [], p: (_, c) => c.ctrlRecovering === false },
      { a: "StartLiveVmClone", params: ["vm1", "ApprovedController"] },
      { a: "FinishVmClone", params: ["vm1"] },
      { a: "DeleteVmFromGit", params: ["vm1"] },
      { a: "PruneLiveVm", params: ["vm1"] },
      { a: "BeginDeleteImage", params: ["img1"] },
      { a: "FinalizeDeleteImage", params: ["img1"] },
    ],
    [],
    {
      imgStatus: { img1: "Absent", img2: "Absent" },
      ctrlRecovering: false,
      vmPhase: { vm1: "Absent", vm2: "Absent" },
    }
  );

  console.log("ALL_IMAGE_LIFECYCLE_TRACE_CHECKS_OK");
}

function appendBeginDeleteStep(rows) {
  const out = rows.map((r) => JSON.parse(JSON.stringify(r)));
  const last = JSON.parse(JSON.stringify(out[out.length - 1].state));
  last.imgStatus.img1 = "Deleting";
  last.dsReady.img1 = false;
  out.push({ action: "BeginDeleteImage", params: ["img1"], state: last });
  return out;
}

function runNegativeConformChecks(tlaDir, tracesDir) {
  const t3 = loadTrace(tracesDir, "image_03_lan_url_import_and_safe_delete.ndjson");
  const t4 = loadTrace(tracesDir, "image_04_clone_reservation_restart_recovery_and_ref_handoff.ndjson");
  const finishCloneIdx = t3.findIndex((r) => r.action === "FinishVmClone");
  const deleteGitIdx = t3.findIndex((r) => r.action === "DeleteVmFromGit");
  const reserveIdx = t4.findIndex((r) => r.action === "ReserveClone");
  const readyIdx = t4.findIndex((r) => r.action === "CompleteImageUpload");

  const restartRow = JSON.parse(JSON.stringify(t4[readyIdx].state));
  restartRow.ctrlRecovering = true;

  const negativeCases = [
    {
      name: "NEG-1-delete-while-vm-running-git-and-live-ref",
      rows: appendBeginDeleteStep(t3.slice(0, finishCloneIdx + 1)),
    },
    {
      name: "NEG-2-delete-after-git-delete-while-live-ref-remains",
      rows: appendBeginDeleteStep(t3.slice(0, deleteGitIdx + 1)),
    },
    {
      name: "NEG-3-delete-while-clone-reserved",
      rows: appendBeginDeleteStep(t4.slice(0, reserveIdx + 1)),
    },
    {
      name: "NEG-4-delete-during-restart-recovery",
      rows: appendBeginDeleteStep([...t4.slice(0, readyIdx + 1), { action: "RestartControlPlane", state: restartRow }]),
    },
  ];

  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "ark-image-neg-conform-"));
  try {
    for (const nc of negativeCases) {
      const tracePath = path.join(tmpRoot, `${nc.name}.ndjson`);
      fs.writeFileSync(tracePath, nc.rows.map((r) => JSON.stringify(r)).join("\n") + "\n", "utf8");
      const res = spawnSync(
        "everystate",
        ["conform", "-config", "ImageLifecycle.cfg", "-trace", tracePath, "ImageLifecycle.tla"],
        { cwd: tlaDir, encoding: "utf8" }
      );
      if (res.error) {
        throw res.error;
      }
      if (res.status === 0) {
        throw new Error(`${nc.name}: expected everystate conform to reject trace, got exit 0`);
      }
    }
  } finally {
    fs.rmSync(tmpRoot, { recursive: true, force: true });
  }
  console.log(`ALL_IMAGE_LIFECYCLE_NEG_CONFORM_REJECTED (${negativeCases.length}/${negativeCases.length})`);
}

function applyExactReplacement(source, target, replacement, label) {
  const firstIdx = source.indexOf(target);
  if (firstIdx < 0) {
    throw new Error(`${label}: target snippet not found in ImageLifecycle.tla`);
  }
  if (source.indexOf(target, firstIdx + 1) >= 0) {
    throw new Error(`${label}: target snippet matched multiple times`);
  }
  return source.slice(0, firstIdx) + replacement + source.slice(firstIdx + target.length);
}

const MUTATION_CASES = [
  {
    name: "IMUT-1-skip-chunk-seq",
    expectedInvariant: "OrderedBoundedChunkUpload",
    target: [
      "    /\\ dvSourceKind[i] = \"Upload\"",
      "    /\\ seq = chunkSeq[i]",
      "    /\\ chunkSeq[i] < MaxChunks",
    ].join("\n"),
    replacement: [
      "    /\\ dvSourceKind[i] = \"Upload\"",
      "    /\\ chunkSeq[i] < MaxChunks",
    ].join("\n"),
  },
  {
    name: "IMUT-2-delete-ignores-reservation",
    expectedInvariant: "NoDeleteDuringActiveClone",
    target: [
      "    /\\ cdiStreamOpen[i] = FALSE",
      "    /\\ (\\A v \\in VMs : cloneReserved[v] # i)",
      "    /\\ (\\A v \\in VMs : vmGitImage[v] # i)",
    ].join("\n"),
    replacement: [
      "    /\\ cdiStreamOpen[i] = FALSE",
      "    /\\ (\\A v \\in VMs : vmGitImage[v] # i)",
    ].join("\n"),
  },
  {
    name: "IMUT-3-delete-ignores-git-ref",
    expectedInvariant: "NoDeleteDuringActiveClone",
    target: [
      "    /\\ cdiStreamOpen[i] = FALSE",
      "    /\\ (\\A v \\in VMs : cloneReserved[v] # i)",
      "    /\\ (\\A v \\in VMs : vmGitImage[v] # i)",
      "    /\\ (\\A v \\in VMs : vmLiveImage[v] # i)",
    ].join("\n"),
    replacement: [
      "    /\\ cdiStreamOpen[i] = FALSE",
      "    /\\ (\\A v \\in VMs : cloneReserved[v] # i)",
      "    /\\ (\\A v \\in VMs : vmLiveImage[v] # i)",
    ].join("\n"),
  },
  {
    name: "IMUT-4-delete-ignores-live-ref",
    expectedInvariant: "NoDeleteDuringActiveClone",
    target: [
      "    /\\ (\\A v \\in VMs : vmGitImage[v] # i)",
      "    /\\ (\\A v \\in VMs : vmLiveImage[v] # i)",
      "    /\\ imgStatus' = [imgStatus EXCEPT ![i] = \"Deleting\"]",
    ].join("\n"),
    replacement: [
      "    /\\ (\\A v \\in VMs : vmGitImage[v] # i)",
      "    /\\ imgStatus' = [imgStatus EXCEPT ![i] = \"Deleting\"]",
    ].join("\n"),
  },
  {
    name: "IMUT-5-delete-during-restart-recovery",
    expectedInvariant: "NoDeleteStartedDuringRecovery",
    target: [
      "BeginDeleteImage(i) ==",
      "    /\\ ~ctrlRecovering",
      "    /\\ imgStatus[i] \\in {\"Ready\", \"Failed\"}",
    ].join("\n"),
    replacement: [
      "BeginDeleteImage(i) ==",
      "    /\\ imgStatus[i] \\in {\"Ready\", \"Failed\"}",
    ].join("\n"),
  },
];

export function runImageLifecycleMutations(tlaDir = process.cwd()) {
  const tlaSource = fs.readFileSync(path.join(tlaDir, "ImageLifecycle.tla"), "utf8");
  const cfgSource = fs.readFileSync(path.join(tlaDir, "ImageLifecycle.cfg"), "utf8");
  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "ark-image-mut-"));

  try {
    for (const tc of MUTATION_CASES) {
      const caseDir = path.join(tmpRoot, tc.name);
      fs.mkdirSync(caseDir, { recursive: true });
      const mutatedTla = applyExactReplacement(tlaSource, tc.target, tc.replacement, tc.name);
      fs.writeFileSync(path.join(caseDir, "ImageLifecycle.tla"), mutatedTla, "utf8");
      fs.writeFileSync(path.join(caseDir, "ImageLifecycle.cfg"), cfgSource, "utf8");
      const res = spawnSync("everystate", ["-workers", "auto", "-config", "ImageLifecycle.cfg", "ImageLifecycle.tla"], {
        cwd: caseDir,
        encoding: "utf8",
      });
      if (res.error) {
        throw res.error;
      }
      if (res.status !== 12) {
        throw new Error(`${tc.name}: expected exit 12, got ${res.status}\nstdout:\n${res.stdout}\nstderr:\n${res.stderr}`);
      }
      const combined = `${res.stdout || ""}\n${res.stderr || ""}`;
      if (!combined.includes(tc.expectedInvariant)) {
        throw new Error(`${tc.name}: exit 12 did not report ${tc.expectedInvariant}\noutput:\n${combined}`);
      }
    }
  } finally {
    fs.rmSync(tmpRoot, { recursive: true, force: true });
  }
  console.log(`ALL_IMAGE_LIFECYCLE_MUTATIONS_CAUGHT (${MUTATION_CASES.length}/${MUTATION_CASES.length} exit 12)`);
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
  runImageLifecycleChecks(opts.tracesDir);
  if (!opts.tracesOnly) {
    runNegativeConformChecks(opts.tlaDir, opts.tracesDir);
    runImageLifecycleMutations(opts.tlaDir);
  }
}
