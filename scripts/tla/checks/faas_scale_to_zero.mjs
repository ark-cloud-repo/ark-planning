import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const CALLERS = ["c1", "c2", "c3"];

function cloneState(s) {
  return JSON.parse(JSON.stringify(s));
}

function initialState() {
  return {
    activeCount: 0,
    activatorOnline: true,
    callerState: { c1: "Idle", c2: "Idle", c3: "Idle" },
    epochScaleUpCount: 0,
    fnRegistered: false,
    idleEligible: false,
    k8sDesiredReplicas: 0,
    k8sEndpointReady: false,
    k8sPodState: "Stopped",
    replicas: 0,
    resolvedHandler: "None",
    runtimeClassName: "None",
    starting: false,
    stopping: false,
    totalColdStarts: 0,
  };
}

function applyStep(prev, action, params = []) {
  const s = cloneState(prev);
  switch (action) {
    case "RegisterFunction": {
      const [rc] = params;
      s.fnRegistered = true;
      s.runtimeClassName = rc;
      s.resolvedHandler = "kata";
      break;
    }
    case "DeleteFunction": {
      s.fnRegistered = false;
      s.runtimeClassName = "None";
      s.resolvedHandler = "None";
      s.replicas = 0;
      s.k8sDesiredReplicas = 0;
      s.k8sPodState = "Stopped";
      s.k8sEndpointReady = false;
      s.idleEligible = false;
      s.epochScaleUpCount = 0;
      break;
    }
    case "InitiateColdStart": {
      const [c] = params;
      s.starting = true;
      s.k8sDesiredReplicas = 1;
      s.k8sPodState = "Pending";
      s.k8sEndpointReady = false;
      s.idleEligible = false;
      s.epochScaleUpCount = 1;
      s.totalColdStarts += 1;
      s.callerState[c] = "WaitingStart";
      break;
    }
    case "CoalesceOnColdStart": {
      const [c] = params;
      s.callerState[c] = "WaitingStart";
      break;
    }
    case "CancelWaitingStartCaller": {
      const [c] = params;
      s.callerState[c] = "Idle";
      break;
    }
    case "K8sPodBecomesReady": {
      s.k8sPodState = "PodReady";
      break;
    }
    case "PublishReadyEndpoint": {
      s.k8sEndpointReady = true;
      s.replicas = 1;
      s.starting = false;
      s.idleEligible = false;
      break;
    }
    case "K8sPodSandboxFail": {
      s.k8sPodState = "SandboxFailed";
      break;
    }
    case "K8sPodStartTimeoutOrFail": {
      s.starting = false;
      s.replicas = 0;
      s.k8sDesiredReplicas = 0;
      s.k8sPodState = "Stopped";
      s.k8sEndpointReady = false;
      s.idleEligible = false;
      s.epochScaleUpCount = 0;
      for (const c of CALLERS) {
        if (s.callerState[c] === "WaitingStart") s.callerState[c] = "FailedStart";
      }
      break;
    }
    case "AcquireWarmSlot": {
      const [c] = params;
      s.activeCount += 1;
      s.idleEligible = false;
      s.callerState[c] = "Executing";
      break;
    }
    case "RejectAtMaxConcurrency": {
      const [c] = params;
      s.callerState[c] = "RejectedLimit";
      break;
    }
    case "FinishExecution": {
      const [c] = params;
      s.activeCount -= 1;
      s.idleEligible = false;
      s.callerState[c] = "Idle";
      break;
    }
    case "ResetTerminalCaller": {
      const [c] = params;
      s.callerState[c] = "Idle";
      break;
    }
    case "AdvanceIdleTimer": {
      s.idleEligible = true;
      break;
    }
    case "BeginIdleSweep": {
      s.stopping = true;
      s.k8sDesiredReplicas = 0;
      s.k8sEndpointReady = false;
      s.idleEligible = false;
      break;
    }
    case "WaitOnInFlightStop": {
      const [c] = params;
      s.callerState[c] = "WaitingStop";
      break;
    }
    case "CompleteIdleSweep": {
      s.stopping = false;
      s.replicas = 0;
      s.k8sPodState = "Stopped";
      s.k8sEndpointReady = false;
      s.epochScaleUpCount = 0;
      for (const c of CALLERS) {
        if (s.callerState[c] === "WaitingStop") s.callerState[c] = "Idle";
      }
      break;
    }
    case "FailIdleSweep": {
      s.stopping = false;
      s.k8sDesiredReplicas = 1;
      s.k8sEndpointReady = true;
      s.replicas = 1;
      for (const c of CALLERS) {
        if (s.callerState[c] === "WaitingStop") s.callerState[c] = "Idle";
      }
      break;
    }
    case "CrashActivator": {
      s.activatorOnline = false;
      s.starting = false;
      s.stopping = false;
      s.idleEligible = false;
      s.activeCount = 0;
      s.callerState = { c1: "Idle", c2: "Idle", c3: "Idle" };
      break;
    }
    case "RehydrateActivatorFromK8s": {
      const isReady =
        s.fnRegistered && s.k8sDesiredReplicas === 1 && s.k8sPodState === "PodReady";
      s.activatorOnline = true;
      s.replicas = isReady ? 1 : 0;
      s.k8sDesiredReplicas = isReady ? 1 : 0;
      s.k8sPodState = isReady ? "PodReady" : "Stopped";
      s.k8sEndpointReady = isReady;
      s.epochScaleUpCount = isReady ? 1 : 0;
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

function buildExpectedFaasTraces() {
  const t1 = buildTraceLines([
    ["RegisterFunction", ["kata-clh"]],
    ["InitiateColdStart", ["c1"]],
    ["CoalesceOnColdStart", ["c2"]],
    ["CoalesceOnColdStart", ["c3"]],
    ["CancelWaitingStartCaller", ["c1"]],
    ["K8sPodBecomesReady", []],
    ["PublishReadyEndpoint", []],
    ["AcquireWarmSlot", ["c2"]],
    ["AcquireWarmSlot", ["c3"]],
    ["RejectAtMaxConcurrency", ["c1"]],
    ["ResetTerminalCaller", ["c1"]],
    ["FinishExecution", ["c2"]],
    ["AcquireWarmSlot", ["c1"]],
    ["FinishExecution", ["c3"]],
    ["FinishExecution", ["c1"]],
  ]);

  const t2 = buildTraceLines([
    ["RegisterFunction", ["kata"]],
    ["InitiateColdStart", ["c1"]],
    ["K8sPodBecomesReady", []],
    ["PublishReadyEndpoint", []],
    ["AcquireWarmSlot", ["c1"]],
    ["FinishExecution", ["c1"]],
    ["AdvanceIdleTimer", []],
    ["BeginIdleSweep", []],
    ["WaitOnInFlightStop", ["c2"]],
    ["FailIdleSweep", []],
    ["AcquireWarmSlot", ["c2"]],
    ["FinishExecution", ["c2"]],
    ["AdvanceIdleTimer", []],
    ["BeginIdleSweep", []],
    ["WaitOnInFlightStop", ["c3"]],
    ["CompleteIdleSweep", []],
    ["InitiateColdStart", ["c3"]],
    ["K8sPodBecomesReady", []],
    ["PublishReadyEndpoint", []],
    ["AcquireWarmSlot", ["c3"]],
    ["FinishExecution", ["c3"]],
  ]);

  const t3 = buildTraceLines([
    ["RegisterFunction", ["kata-clh"]],
    ["InitiateColdStart", ["c1"]],
    ["CoalesceOnColdStart", ["c2"]],
    ["K8sPodSandboxFail", []],
    ["K8sPodStartTimeoutOrFail", []],
    ["ResetTerminalCaller", ["c1"]],
    ["ResetTerminalCaller", ["c2"]],
    ["InitiateColdStart", ["c1"]],
    ["K8sPodBecomesReady", []],
    ["PublishReadyEndpoint", []],
    ["CrashActivator", []],
    ["RehydrateActivatorFromK8s", []],
    ["AdvanceIdleTimer", []],
    ["BeginIdleSweep", []],
    ["CompleteIdleSweep", []],
    ["DeleteFunction", []],
  ]);

  return {
    "faas_01_cold_start_coalescing_and_max_concurrency.ndjson": t1,
    "faas_02_idle_sweep_race_with_incoming_acquire.ndjson": t2,
    "faas_03_pod_readiness_timeout_recovery_and_kata_handler.ndjson": t3,
  };
}

export function runFaasScaleToZeroChecks(tracesDir) {
  const expected = buildExpectedFaasTraces();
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
    name: "FMUT-1-duplicate-scaleup-instead-of-coldstart-coalescing",
    expectedInvariant: "ColdStartCoalescingSingleScaleUp",
    target: [
      "CoalesceOnColdStart(c) ==",
      "    /\\ activatorOnline = TRUE",
      "    /\\ fnRegistered = TRUE",
      '    /\\ callerState[c] = "Idle"',
      "    /\\ ~stopping",
      "    /\\ replicas = 0",
      "    /\\ starting = TRUE",
      '    /\\ callerState\' = [callerState EXCEPT ![c] = "WaitingStart"]',
      "    /\\ UNCHANGED <<",
      "        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,",
      "        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,",
      "        stopping, idleEligible, activeCount, epochScaleUpCount, totalColdStarts",
      "       >>",
    ].join("\n"),
    replacement: [
      "CoalesceOnColdStart(c) ==",
      "    /\\ activatorOnline = TRUE",
      "    /\\ fnRegistered = TRUE",
      '    /\\ callerState[c] = "Idle"',
      "    /\\ ~stopping",
      "    /\\ replicas = 0",
      "    /\\ starting = TRUE",
      "    /\\ epochScaleUpCount < 2",
      "    /\\ epochScaleUpCount' = epochScaleUpCount + 1",
      '    /\\ callerState\' = [callerState EXCEPT ![c] = "WaitingStart"]',
      "    /\\ UNCHANGED <<",
      "        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,",
      "        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,",
      "        stopping, idleEligible, activeCount, totalColdStarts",
      "       >>",
    ].join("\n"),
  },
  {
    name: "FMUT-2-acquire-bypasses-max-concurrency-cap",
    expectedInvariant: "MaxConcurrencyEnforced",
    target: [
      "    /\\ activeCount < MaxConcurrency",
      "    /\\ activeCount' = activeCount + 1",
    ].join("\n"),
    replacement: [
      "    /\\ activeCount <= MaxConcurrency",
      "    /\\ activeCount' = activeCount + 1",
    ].join("\n"),
    typeOkRelax: [
      "    /\\ activeCount \\in 0..MaxConcurrency",
      "    /\\ activeCount \\in 0..(MaxConcurrency + 1)",
    ],
  },
  {
    name: "FMUT-3-invoke-before-k8s-endpointslice-ready",
    expectedInvariant: "ActiveExecutionRequiresReadyMicroVm",
    target: [
      "K8sPodBecomesReady ==",
      "    /\\ k8sDesiredReplicas = 1",
      '    /\\ k8sPodState = "Pending"',
      "    /\\ resolvedHandler \\in TalosV195ContainerdHandlers",
      '    /\\ k8sPodState\' = "PodReady"',
      "    /\\ UNCHANGED <<",
      "        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,",
      "        replicas, k8sDesiredReplicas, k8sEndpointReady, starting, stopping,",
      "        idleEligible, activeCount, epochScaleUpCount, totalColdStarts,",
      "        callerState",
      "       >>",
    ].join("\n"),
    replacement: [
      "K8sPodBecomesReady ==",
      "    /\\ k8sDesiredReplicas = 1",
      '    /\\ k8sPodState = "Pending"',
      "    /\\ resolvedHandler \\in TalosV195ContainerdHandlers",
      '    /\\ k8sPodState\' = "PodReady"',
      "    /\\ replicas' = 1",
      "    /\\ starting' = FALSE",
      "    /\\ UNCHANGED <<",
      "        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,",
      "        k8sDesiredReplicas, k8sEndpointReady, stopping,",
      "        idleEligible, activeCount, epochScaleUpCount, totalColdStarts,",
      "        callerState",
      "       >>",
    ].join("\n"),
    extraReplace: [
      '    /\\ k8sPodState = "PodReady"\n    /\\ k8sEndpointReady = TRUE\n    /\\ activeCount < MaxConcurrency',
      '    /\\ k8sPodState = "PodReady"\n    /\\ activeCount < MaxConcurrency',
    ],
    secondExtraReplace: [
      "    /\\ ((activatorOnline /\\ ~starting /\\ ~stopping) =>\n            (k8sDesiredReplicas = replicas\n             /\\ (replicas = 0 => (k8sPodState = \"Stopped\" /\\ ~k8sEndpointReady))\n             /\\ (replicas = 1 => (k8sPodState = \"PodReady\" /\\ k8sEndpointReady))))",
      "    /\\ ((activatorOnline /\\ ~starting /\\ ~stopping) =>\n            (k8sDesiredReplicas = replicas))",
    ],
  },
  {
    name: "FMUT-4-idle-sweep-stops-while-active-requests-running",
    expectedInvariant: "NeverSweepWhileActiveOrStarting",
    target: [
      "BeginIdleSweep ==",
      "    /\\ activatorOnline = TRUE",
      "    /\\ fnRegistered = TRUE",
      "    /\\ replicas = 1",
      "    /\\ activeCount = 0",
      "    /\\ WaitingStartCallers = {}",
      "    /\\ ~starting",
      "    /\\ ~stopping",
      "    /\\ idleEligible = TRUE",
    ].join("\n"),
    replacement: [
      "BeginIdleSweep ==",
      "    /\\ activatorOnline = TRUE",
      "    /\\ fnRegistered = TRUE",
      "    /\\ replicas = 1",
      "    /\\ ~starting",
      "    /\\ ~stopping",
    ].join("\n"),
  },
  {
    name: "FMUT-5-idle-sweep-steals-pod-from-woken-coalesced-waiters",
    expectedInvariant: "NeverSweepWhileActiveOrStarting",
    target: [
      "AdvanceIdleTimer ==",
      "    /\\ activatorOnline = TRUE",
      "    /\\ fnRegistered = TRUE",
      "    /\\ replicas = 1",
      '    /\\ k8sPodState = "PodReady"',
      "    /\\ k8sEndpointReady = TRUE",
      "    /\\ activeCount = 0",
      "    /\\ WaitingStartCallers = {}",
    ].join("\n"),
    replacement: [
      "AdvanceIdleTimer ==",
      "    /\\ activatorOnline = TRUE",
      "    /\\ fnRegistered = TRUE",
      "    /\\ replicas = 1",
      '    /\\ k8sPodState = "PodReady"',
      "    /\\ k8sEndpointReady = TRUE",
      "    /\\ activeCount = 0",
    ].join("\n"),
    extraReplace: [
      "BeginIdleSweep ==\n    /\\ activatorOnline = TRUE\n    /\\ fnRegistered = TRUE\n    /\\ replicas = 1\n    /\\ activeCount = 0\n    /\\ WaitingStartCallers = {}",
      "BeginIdleSweep ==\n    /\\ activatorOnline = TRUE\n    /\\ fnRegistered = TRUE\n    /\\ replicas = 1\n    /\\ activeCount = 0",
    ],
  },
  {
    name: "FMUT-6-coldstart-timeout-leaks-running-k8s-deployment-replica",
    expectedInvariant: "NoOrphanMicroVmOnFailureOrZero",
    target: [
      "    /\\ starting' = FALSE",
      "    /\\ replicas' = 0",
      "    /\\ k8sDesiredReplicas' = 0",
      '    /\\ k8sPodState\' = "Stopped"',
    ].join("\n"),
    replacement: [
      "    /\\ starting' = FALSE",
      "    /\\ replicas' = 0",
      "    /\\ k8sDesiredReplicas' = 1",
      '    /\\ k8sPodState\' = "Pending"',
    ].join("\n"),
  },
  {
    name: "FMUT-7-leader-caller-cancel-aborts-start-leaving-orphan-deployment",
    expectedInvariant: "NoOrphanMicroVmOnFailureOrZero",
    target: [
      "CancelWaitingStartCaller(c) ==",
      "    /\\ activatorOnline = TRUE",
      '    /\\ callerState[c] = "WaitingStart"',
      '    /\\ callerState\' = [callerState EXCEPT ![c] = "Idle"]',
      "    /\\ UNCHANGED <<",
      "        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,",
      "        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady, starting,",
      "        stopping, idleEligible, activeCount, epochScaleUpCount, totalColdStarts",
      "       >>",
    ].join("\n"),
    replacement: [
      "CancelWaitingStartCaller(c) ==",
      "    /\\ activatorOnline = TRUE",
      '    /\\ callerState[c] = "WaitingStart"',
      "    /\\ starting' = FALSE",
      '    /\\ callerState\' = [callerState EXCEPT ![c] = "Idle"]',
      "    /\\ UNCHANGED <<",
      "        activatorOnline, fnRegistered, runtimeClassName, resolvedHandler,",
      "        replicas, k8sDesiredReplicas, k8sPodState, k8sEndpointReady,",
      "        stopping, idleEligible, activeCount, epochScaleUpCount, totalColdStarts",
      "       >>",
    ].join("\n"),
  },
  {
    name: "FMUT-8-talos-v195-unmapped-kata-clh-handler-rejected",
    expectedInvariant: "TalosV195KataHandlerCompatibility",
    target: [
      "ResolveHandlerForTalosV195(rc) ==",
      '    CASE rc = "kata" -> "kata"',
      '      [] rc = "kata-clh" -> "kata"',
      '      [] rc = "kata-qemu" -> "kata"',
      '      [] OTHER -> "None"',
    ].join("\n"),
    replacement: [
      "ResolveHandlerForTalosV195(rc) ==",
      '    CASE rc = "kata" -> "kata"',
      '      [] rc = "kata-clh" -> "kata-clh"',
      '      [] rc = "kata-qemu" -> "kata-qemu"',
      '      [] OTHER -> "None"',
    ].join("\n"),
  },
];

function applyExactReplacement(src, target, replacement, label) {
  if (!src.includes(target)) {
    throw new Error(`${label}: target block not found in FaasScaleToZero.tla`);
  }
  return src.replace(target, replacement);
}

export function verifyFaasConformAndMutations(baseDir) {
  const tracesDir = path.join(baseDir, "traces");
  const traceFiles = runFaasScaleToZeroChecks(tracesDir);

  for (const tf of traceFiles) {
    const tracePath = path.join(tracesDir, tf);
    const obsCount = fs.readFileSync(tracePath, "utf8").trim().split(/\r?\n/).length;
    const res = spawnSync(
      "everystate",
      ["conform", "-config", "FaasScaleToZero.cfg", "-trace", tracePath, "FaasScaleToZero.tla"],
      { cwd: baseDir, encoding: "utf8" }
    );
    if (res.status !== 0) {
      throw new Error(
        `conform failed on ${tf} (exit ${res.status}):\n${res.stdout}\n${res.stderr}`
      );
    }
    console.log(`CONFORM_PASS ${tf} (${obsCount} observations, exit 0)`);
  }

  const tlaSource = fs.readFileSync(path.join(baseDir, "FaasScaleToZero.tla"), "utf8");
  const cfgSource = fs.readFileSync(path.join(baseDir, "FaasScaleToZero.cfg"), "utf8");
  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "ark-faas-scale-to-zero-mut-"));

  try {
    for (const tc of MUTATION_CASES) {
      let mutated = applyExactReplacement(tlaSource, tc.target, tc.replacement, tc.name);
      if (tc.typeOkRelax) {
        mutated = applyExactReplacement(
          mutated,
          tc.typeOkRelax[0],
          tc.typeOkRelax[1],
          tc.name + "-typeok"
        );
      }
      if (tc.extraReplace) {
        mutated = applyExactReplacement(
          mutated,
          tc.extraReplace[0],
          tc.extraReplace[1],
          tc.name + "-extra"
        );
      }
      if (tc.secondExtraReplace) {
        mutated = applyExactReplacement(
          mutated,
          tc.secondExtraReplace[0],
          tc.secondExtraReplace[1],
          tc.name + "-extra2"
        );
      }
      const caseDir = path.join(tmpRoot, tc.name);
      fs.mkdirSync(caseDir, { recursive: true });
      fs.writeFileSync(path.join(caseDir, "FaasScaleToZero.tla"), mutated, "utf8");
      fs.writeFileSync(path.join(caseDir, "FaasScaleToZero.cfg"), cfgSource, "utf8");
      const res = spawnSync(
        "everystate",
        ["-workers", "auto", "-config", "FaasScaleToZero.cfg", "FaasScaleToZero.tla"],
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
  console.log(`ALL_FAAS_SCALE_TO_ZERO_MUTATIONS_CAUGHT (${MUTATION_CASES.length}/${MUTATION_CASES.length} exit 12)`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const baseDir = process.argv[2]
    ? path.resolve(process.argv[2])
    : path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../../specs/tla");
  verifyFaasConformAndMutations(baseDir);
}
