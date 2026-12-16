import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

function loadTrace(tracesDir, name) {
  return fs
    .readFileSync(path.join(tracesDir, name), "utf8")
    .trim()
    .split(/\r?\n/)
    .filter(Boolean)
    .map((line) => JSON.parse(line));
}

function checkBootTrace(tracesDir, name, steps, forbidden = [], wantFinal = null) {
  const obs = loadTrace(tracesDir, name);
  let idx = 0;
  for (let i = 0; i < obs.length; i++) {
    const cur = obs[i].state;
    const prev = i > 0 ? obs[i - 1].state : null;
    const act = obs[i].action || "";
    if (act) {
      for (const fa of forbidden) {
        if (act === fa) {
          throw new Error(`${name}: forbidden ${fa} at line ${i + 1}`);
        }
      }
      if (idx < steps.length) {
        const step = steps[idx];
        if (act === step.a && (!step.p || step.p(prev, cur))) {
          idx++;
        }
      }
    }
  }
  if (idx !== steps.length) {
    throw new Error(`${name}: missing step #${idx} ${steps[idx].a}`);
  }
  if (wantFinal) {
    const last = obs[obs.length - 1].state;
    for (const [k, v] of Object.entries(wantFinal)) {
      if (last[k] !== v) {
        throw new Error(`${name}: final ${k}=${last[k]}, want ${v}`);
      }
    }
  }
}

export function runTlsBootChecks(tracesDir = path.resolve(process.cwd(), "traces")) {
  checkBootTrace(
    tracesDir,
    "tlsboot_01_fresh_normal_and_ip_change.ndjson",
    [
      { a: "PreflightPass" },
      { a: "WriteSelfCAKey", p: (_, c) => c.pvc.ca_key === "Self" && c.pvc.ca_crt === "Absent" },
      { a: "SyncAfterCAKey", p: (_, c) => c.caKeyDurable && c.pvcSynced },
      { a: "WriteSelfCACrt", p: (_, c) => c.pvc.ca_crt === "Self" && c.pvc.ca_key === "Self" && c.prevCAKeyDurable },
      { a: "SyncAfterCACrt", p: (_, c) => c.caCrtDurable && c.pvcSynced },
      { a: "WriteSelfLeafCrt", p: (_, c) => c.leafPhase === "CrtOnly" && c.prevCACrtDurable },
      { a: "WriteSelfLeafKey", p: (_, c) => c.leafPhase === "PairValid" },
      { a: "SyncAndVerifyPVC", p: (_, c) => c.phase === "PVCSynced" && c.pvcSynced },
      {
        a: "PublishOutAndFlux",
        p: (_, c) =>
          c.outPublished === "Self" &&
          c.fluxCA === "Self" &&
          c.prevPhase === "PVCSynced" &&
          c.prevPVCSynced &&
          c.outLeafGen === 1,
      },
      { a: "IdempotentRestart" },
      { a: "PublishOutAndFlux" },
      { a: "RotateNodeIP" },
      {
        a: "PublishOutAndFlux",
        p: (_, c) =>
          c.ipRotations === 1 &&
          c.outPublished === "Self" &&
          c.outLeafGen === 2 &&
          c.prevOutLeafGen === 1 &&
          c.prevPhase === "PVCSynced" &&
          c.prevPVCSynced,
      },
    ],
    ["SyncPVCFail", "DetectOutConflict", "RejectExternalWithoutValidSecret"],
    { phase: "Published", outPublished: "Self", fluxCA: "Self" }
  );
  checkBootTrace(
    tracesDir,
    "tlsboot_02_crash_after_cakey_and_recover_ip_change.ndjson",
    [
      {
        a: "WriteSelfCAKey",
        p: (_, c) =>
          c.pvc.ca_key === "Self" &&
          c.pvc.ca_crt === "Absent" &&
          c.pvc.tls_crt === "Absent" &&
          c.pvc.tls_key === "Absent",
      },
      { a: "SyncAfterCAKey", p: (_, c) => c.caKeyDurable && c.pvcSynced && c.pvc.ca_crt === "Absent" },
      {
        a: "CrashAndRestart",
        p: (p, c) =>
          p &&
          p.caKeyDurable &&
          !p.caCrtDurable &&
          p.pvc.ca_key === "Self" &&
          p.pvc.ca_crt === "Absent" &&
          p.pvc.tls_crt === "Absent" &&
          p.pvc.tls_key === "Absent" &&
          c.phase === "Idle" &&
          c.pvc.ca_key === "Self" &&
          c.pvc.ca_crt === "Absent" &&
          c.pvc.tls_crt === "Absent" &&
          c.pvc.tls_key === "Absent" &&
          c.outPublished === "None" &&
          c.outLeafGen === 0,
      },
      { a: "SyncAfterCAKey" },
      { a: "WriteSelfCACrt", p: (_, c) => c.prevCAKeyDurable },
      { a: "PublishOutAndFlux", p: (_, c) => c.outPublished === "Self" && c.outLeafGen === 1 },
      { a: "RotateNodeIP" },
      { a: "PublishOutAndFlux", p: (_, c) => c.ipRotations === 1 && c.outLeafGen === 2 },
    ],
    [],
    { phase: "Published", outPublished: "Self" }
  );
  checkBootTrace(
    tracesDir,
    "tlsboot_03_crash_after_cacrt_and_recover_ip_change.ndjson",
    [
      {
        a: "WriteSelfCACrt",
        p: (_, c) =>
          c.pvc.ca_crt === "Self" &&
          c.pvc.tls_crt === "Absent" &&
          c.pvc.tls_key === "Absent" &&
          c.prevCAKeyDurable,
      },
      {
        a: "SyncAfterCACrt",
        p: (_, c) => c.caCrtDurable && c.pvcSynced && c.pvc.tls_crt === "Absent" && c.pvc.tls_key === "Absent",
      },
      {
        a: "CrashAndRestart",
        p: (p, c) =>
          p &&
          p.caCrtDurable &&
          p.pvc.ca_key === "Self" &&
          p.pvc.ca_crt === "Self" &&
          p.pvc.tls_crt === "Absent" &&
          p.pvc.tls_key === "Absent" &&
          c.phase === "Idle" &&
          c.leafPhase === "None" &&
          c.pvc.ca_key === "Self" &&
          c.pvc.ca_crt === "Self" &&
          c.pvc.tls_crt === "Absent" &&
          c.pvc.tls_key === "Absent" &&
          c.outPublished === "None" &&
          c.outLeafGen === 0,
      },
      { a: "SyncAfterCACrt" },
      { a: "WriteSelfLeafCrt", p: (_, c) => c.prevCACrtDurable },
      { a: "PublishOutAndFlux", p: (_, c) => c.outPublished === "Self" && c.outLeafGen === 1 },
      { a: "RotateNodeIP" },
      { a: "PublishOutAndFlux", p: (_, c) => c.ipRotations === 1 && c.outLeafGen === 2 },
    ],
    [],
    { phase: "Published", outPublished: "Self" }
  );
  checkBootTrace(
    tracesDir,
    "tlsboot_04_crash_after_tlscrt_and_recover_ip_change.ndjson",
    [
      {
        a: "WriteSelfLeafCrt",
        p: (_, c) =>
          c.leafPhase === "CrtOnly" &&
          c.pvc.tls_crt === "Self" &&
          c.pvc.tls_key === "Absent" &&
          c.prevCACrtDurable,
      },
      {
        a: "CrashAndRestart",
        p: (p, c) =>
          p &&
          p.leafPhase === "CrtOnly" &&
          p.pvc.ca_key === "Self" &&
          p.pvc.ca_crt === "Self" &&
          p.pvc.tls_crt === "Self" &&
          p.pvc.tls_key === "Absent" &&
          c.phase === "Idle" &&
          c.leafPhase === "Stale" &&
          c.pvc.tls_crt === "Self" &&
          c.pvc.tls_key === "Absent" &&
          c.outPublished === "None" &&
          c.outLeafGen === 0,
      },
      { a: "SyncAfterCACrt" },
      { a: "WriteSelfLeafCrt", p: (_, c) => c.prevCACrtDurable },
      { a: "WriteSelfLeafKey" },
      { a: "PublishOutAndFlux", p: (_, c) => c.outPublished === "Self" && c.outLeafGen === 1 },
      { a: "RotateNodeIP" },
      { a: "PublishOutAndFlux", p: (_, c) => c.ipRotations === 1 && c.outLeafGen === 2 },
    ],
    [],
    { phase: "Published", outPublished: "Self" }
  );
  checkBootTrace(
    tracesDir,
    "tlsboot_05_sync_failure_retry_blocks_publish_until_synced.ndjson",
    [
      { a: "WriteSelfLeafKey" },
      {
        a: "SyncPVCFail",
        p: (_, c) => c.phase === "FailedSync" && !c.pvcSynced && c.outPublished === "None" && c.outLeafGen === 0 && c.fluxCA === "None",
      },
      { a: "CrashAndRestart" },
      { a: "PreflightPass" },
      {
        a: "SyncPVCFail",
        p: (_, c) => c.phase === "FailedSync" && !c.pvcSynced && c.outPublished === "None" && c.outLeafGen === 0 && c.fluxCA === "None",
      },
      { a: "CrashAndRestart" },
      { a: "SyncAndVerifyPVC", p: (_, c) => c.pvcSynced },
      { a: "PublishOutAndFlux", p: (_, c) => c.outPublished === "Self" && c.outLeafGen === 1 && c.prevPhase === "PVCSynced" },
    ],
    [],
    { phase: "Published", outPublished: "Self" }
  );
  checkBootTrace(
    tracesDir,
    "tlsboot_06_external_keyless_preserved_and_valid_replacement.ndjson",
    [
      {
        a: "RejectExternalWithoutValidSecret",
        p: (_, c) =>
          c.phase === "FailedPreserved" &&
          c.pvc.ca_crt === "ExtA" &&
          c.pvc.ca_key === "Absent" &&
          c.outPublished === "None",
      },
      { a: "SwitchSecret" },
      {
        a: "RejectExternalWithoutValidSecret",
        p: (_, c) =>
          c.phase === "FailedPreserved" &&
          c.pvc.ca_crt === "ExtA" &&
          c.pvc.ca_key === "Absent" &&
          c.outPublished === "None",
      },
      { a: "SwitchSecret" },
      { a: "WriteExtBCACrt", p: (_, c) => c.pvc.ca_crt === "ExtB" && c.pvc.ca_key === "Absent" },
      { a: "SyncAfterExtBCACrt" },
      { a: "WriteExtBLeafCrt", p: (_, c) => c.prevCACrtDurable },
      { a: "WriteExtBLeafKey" },
      { a: "SyncAndVerifyPVC" },
      {
        a: "PublishOutAndFlux",
        p: (_, c) =>
          c.outPublished === "ExtB" &&
          c.fluxCA === "ExtB" &&
          c.pvc.ca_key === "Absent" &&
          c.outLeafGen === 2 &&
          c.prevPhase === "PVCSynced",
      },
    ],
    ["WriteSelfCAKey", "WriteSelfCACrt"],
    { phase: "Published", outPublished: "ExtB", fluxCA: "ExtB" }
  );
  checkBootTrace(
    tracesDir,
    "tlsboot_07_outdir_conflict_blocks_before_pvc_and_recovers.ndjson",
    [
      { a: "PublishOutAndFlux", p: (_, c) => c.outPublished === "Self" && c.outLeafGen === 1 },
      { a: "RotateNodeIP", p: (_, c) => c.outConflict && c.leafPhase === "Stale" },
      {
        a: "DetectOutConflict",
        p: (p, c) =>
          c.phase === "FailedConflict" &&
          c.outPublished === "Self" &&
          c.outLeafGen === 1 &&
          JSON.stringify(c.pvc) === JSON.stringify(p.pvc),
      },
      { a: "ClearOutConflict", p: (_, c) => !c.outConflict },
      { a: "SyncAfterCACrt" },
      {
        a: "PublishOutAndFlux",
        p: (_, c) =>
          c.ipRotations === 1 &&
          c.outPublished === "Self" &&
          c.outLeafGen === 2 &&
          c.prevOutLeafGen === 1 &&
          c.prevPhase === "PVCSynced",
      },
    ],
    [],
    { phase: "Published", outPublished: "Self" }
  );
  console.log("ALL_BOOT_TRACE_CHECKS_OK");
}

function parseTracesDirArg(argv) {
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--traces-dir") {
      if (i + 1 >= argv.length) {
        throw new Error("--traces-dir requires a value");
      }
      return path.resolve(argv[i + 1]);
    }
  }
  return path.resolve(process.cwd(), "traces");
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  runTlsBootChecks(parseTracesDirArg(process.argv.slice(2)));
}
