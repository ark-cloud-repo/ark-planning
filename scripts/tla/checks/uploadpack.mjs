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

function checkUploadPackTrace(tracesDir, name, steps, forbidden = [], wantFinal = null) {
  const obs = loadTrace(tracesDir, name);
  let idx = 0;
  for (let i = 0; i < obs.length; i++) {
    const cur = obs[i].state;
    const prev = i > 0 ? obs[i - 1].state : null;
    const act = obs[i].action || "";
    const req = Array.isArray(obs[i].params) && obs[i].params.length > 0 ? obs[i].params[0] : "";
    if (act) {
      for (const [fa, fr] of forbidden) {
        if (act === fa && req === fr) {
          throw new Error(`${name}: forbidden ${fa}(${fr}) at line ${i + 1}`);
        }
      }
      if (idx < steps.length) {
        const step = steps[idx];
        if (act === step.a && req === step.r && (!step.p || step.p(prev, cur))) {
          idx++;
        }
      }
    }
  }
  if (idx !== steps.length) {
    throw new Error(`${name}: missing step #${idx} ${steps[idx].a}(${steps[idx].r})`);
  }
  if (wantFinal) {
    const last = obs[obs.length - 1].state;
    for (const [k, v] of Object.entries(wantFinal)) {
      if (last.phase[k] !== v) {
        throw new Error(`${name}: final phase[${k}]=${last.phase[k]}, want ${v}`);
      }
    }
  }
}

export function runUploadPackChecks(tracesDir = path.resolve(process.cwd(), "traces")) {
  for (const r of ["r1", "r2"]) {
    checkUploadPackTrace(tracesDir, "uploadpack_01_slot_busy_and_retry.ndjson", [
      { a: "AcquireSlot", r },
      { a: "ReserveUnit", r },
      { a: "StartStreaming", r },
      { a: "BeginCloseDone", r },
      { a: "ReleaseBudget", r },
      { a: "ReleaseSlot", r },
    ]);
  }
  checkUploadPackTrace(
    tracesDir,
    "uploadpack_01_slot_busy_and_retry.ndjson",
    [
      {
        a: "RejectSlotBusy",
        r: "r3",
        p: (_, c) => c.slotsUsed === 2 && c.hasSlot.r1 && c.hasSlot.r2 && c.held.r3 === 0 && c.phase.r3 === "RejectedBusy",
      },
      { a: "Retry", r: "r3" },
      { a: "AcquireSlot", r: "r3" },
      { a: "ReserveUnit", r: "r3", p: (_, c) => c.held.r3 === 1 },
      { a: "StartStreaming", r: "r3" },
      { a: "BeginCloseDone", r: "r3" },
      { a: "ReleaseBudget", r: "r3" },
      { a: "ReleaseSlot", r: "r3", p: (_, c) => c.phase.r3 === "Done" },
    ],
    [],
    { r1: "Done", r2: "Done", r3: "Done" }
  );
  checkUploadPackTrace(
    tracesDir,
    "uploadpack_02_concurrent_budget_reject_and_retry.ndjson",
    [
      { a: "ReserveUnit", r: "r1", p: (_, c) => c.held.r1 === 2 },
      { a: "ReserveUnit", r: "r2", p: (_, c) => c.held.r2 === 1 && c.budgetUsed === 3 },
      {
        a: "BudgetRejected",
        r: "r2",
        p: (_, c) => c.held.r2 === 1 && c.phase.r2 === "Closing" && c.outcome.r2 === "RejectedBudget",
      },
      { a: "ReleaseBudget", r: "r2", p: (_, c) => c.held.r2 === 0 },
      { a: "ReleaseSlot", r: "r2", p: (_, c) => c.phase.r2 === "RejectedBudget" },
      { a: "Retry", r: "r2" },
      { a: "AcquireSlot", r: "r2" },
      { a: "ReserveUnit", r: "r2", p: (_, c) => c.held.r2 === 2 },
      { a: "BeginCloseDone", r: "r2" },
      { a: "ReleaseBudget", r: "r2" },
      { a: "ReleaseSlot", r: "r2", p: (_, c) => c.phase.r2 === "Done" },
    ],
    [],
    { r1: "Done", r2: "Done", r3: "Idle" }
  );
  checkUploadPackTrace(
    tracesDir,
    "uploadpack_03_concurrent_cancel_inflight_frees_slot_and_budget.ndjson",
    [
      { a: "ReserveUnit", r: "r1", p: (_, c) => c.held.r1 === 2 },
      { a: "StartStreaming", r: "r1" },
      { a: "AcquireSlot", r: "r2" },
      { a: "ReserveUnit", r: "r2", p: (_, c) => c.held.r2 === 1 && c.budgetUsed === 3 && c.phase.r2 === "Reserving" },
      {
        a: "BeginCloseCancel",
        r: "r2",
        p: (p, c) => p && p.phase.r2 === "Reserving" && c.held.r2 === 1 && c.phase.r2 === "Closing" && c.outcome.r2 === "Canceled",
      },
      {
        a: "ReleaseBudget",
        r: "r2",
        p: (_, c) => c.held.r2 === 0 && c.budgetUsed === 2 && c.budgetRelCount.r2 === 1,
      },
      {
        a: "ReleaseSlot",
        r: "r2",
        p: (_, c) => c.phase.r2 === "Canceled" && c.slotRelCount.r2 === 1 && c.slotsUsed === 1,
      },
      { a: "AcquireSlot", r: "r3" },
      { a: "ReserveUnit", r: "r3", p: (_, c) => c.held.r3 === 1 },
      { a: "BeginCloseDone", r: "r3" },
      { a: "ReleaseBudget", r: "r3" },
      { a: "ReleaseSlot", r: "r3", p: (_, c) => c.phase.r3 === "Done" },
      { a: "BeginCloseDone", r: "r1" },
      { a: "ReleaseBudget", r: "r1" },
      { a: "ReleaseSlot", r: "r1", p: (_, c) => c.phase.r1 === "Done" },
    ],
    [["BudgetRejected", "r2"]],
    { r1: "Done", r2: "Canceled", r3: "Done" }
  );
  checkUploadPackTrace(
    tracesDir,
    "uploadpack_04_write_failure_releases_budget_and_slot_then_retry.ndjson",
    [
      { a: "ReserveUnit", r: "r1", p: (_, c) => c.held.r1 === 2 },
      { a: "StartStreaming", r: "r1" },
      { a: "BeginCloseWriteFail", r: "r1", p: (_, c) => c.held.r1 === 2 },
      { a: "ReleaseBudget", r: "r1", p: (_, c) => c.held.r1 === 0 },
      { a: "ReleaseSlot", r: "r1", p: (_, c) => c.phase.r1 === "FailedWrite" },
      { a: "Retry", r: "r1" },
      { a: "AcquireSlot", r: "r1" },
      { a: "ReserveUnit", r: "r1", p: (_, c) => c.held.r1 === 2 },
      { a: "BeginCloseDone", r: "r1" },
      { a: "ReleaseBudget", r: "r1" },
      { a: "ReleaseSlot", r: "r1", p: (_, c) => c.phase.r1 === "Done" },
    ],
    [],
    { r1: "Done", r2: "Idle", r3: "Idle" }
  );
  checkUploadPackTrace(
    tracesDir,
    "uploadpack_05_stalled_io_deadline_releases_and_recovers.ndjson",
    [
      { a: "AcquireSlot", r: "r1" },
      { a: "BeginCloseCancel", r: "r1", p: (p, c) => p && p.phase.r1 === "HoldingSlot" && c.held.r1 === 0 },
      { a: "ReleaseSlot", r: "r1", p: (_, c) => c.phase.r1 === "Canceled" },
      { a: "AcquireSlot", r: "r2" },
      { a: "ReserveUnit", r: "r2", p: (_, c) => c.held.r2 === 2 },
      { a: "StartStreaming", r: "r2" },
      { a: "BeginCloseWriteFail", r: "r2", p: (_, c) => c.held.r2 === 2 },
      { a: "ReleaseBudget", r: "r2", p: (_, c) => c.held.r2 === 0 },
      { a: "ReleaseSlot", r: "r2", p: (_, c) => c.phase.r2 === "FailedWrite" },
      { a: "AcquireSlot", r: "r3" },
      { a: "ReserveUnit", r: "r3", p: (_, c) => c.held.r3 === 1 },
      { a: "StartStreaming", r: "r3" },
      { a: "BeginCloseDone", r: "r3" },
      { a: "ReleaseBudget", r: "r3" },
      { a: "ReleaseSlot", r: "r3", p: (_, c) => c.phase.r3 === "Done" },
    ],
    [],
    { r1: "Canceled", r2: "FailedWrite", r3: "Done" }
  );
  console.log("ALL_UPLOADPACK_TRACE_CHECKS_OK");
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
  runUploadPackChecks(parseTracesDirArg(process.argv.slice(2)));
}
