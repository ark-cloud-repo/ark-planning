import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const FLUX_SECRETS = new Set(["raw_url_static", "raw_url_h1", "raw_url_h2"]);

function loadTrace(tracesDir, name) {
  return fs
    .readFileSync(path.join(tracesDir, name), "utf8")
    .trim()
    .split(/\r?\n/)
    .filter(Boolean)
    .map((line) => JSON.parse(line));
}

function checkFluxTrace(tracesDir, name, steps, forbidden = [], wantFinal = null) {
  const obs = loadTrace(tracesDir, name);
  let idx = 0;
  for (let i = 0; i < obs.length; i++) {
    const cur = obs[i].state;
    const prev = i > 0 ? obs[i - 1].state : null;
    for (const k of ["c1", "c2"]) {
      if (
        FLUX_SECRETS.has(cur.lastPriErr[k]) ||
        FLUX_SECRETS.has(cur.lastSecErr[k]) ||
        FLUX_SECRETS.has(cur.warnToken[k]) ||
        FLUX_SECRETS.has(cur.errToken[k])
      ) {
        throw new Error(`${name}: secret token leaked at line ${i + 1} for ${k}`);
      }
    }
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

export function runFluxChecks(tracesDir = path.resolve(process.cwd(), "traces")) {
  checkFluxTrace(
    tracesDir,
    "flux_01_late_response_reordering.ndjson",
    [
      { a: "StartTenantNotify", params: ["c1"] },
      { a: "PrimaryPatchOK", params: ["c1"], p: (_, c) => c.patchCount.c1 === 2 },
      { a: "BeginGet", params: ["c1"] },
      { a: "StartTenantNotify", params: ["c2"] },
      { a: "PrimaryPatchOK", params: ["c2"], p: (_, c) => c.patchCount.c2 === 2 },
      { a: "BeginGet", params: ["c2"] },
      { a: "RotateReceiver", p: (_, c) => c.k8sPath === "h2" },
      {
        a: "CompleteGetStore",
        params: ["c2", "h2"],
        p: (_, c) => c.cachedPath === "h2" && c.cacheGen === 1 && c.everCachedH2 === true,
      },
      { a: "WebhookPostOK", params: ["c2"] },
      { a: "FinishNotify", params: ["c2"], p: (_, c) => c.result.c2 === "ok" && c.warning.c2 === "none" },
      { a: "CompleteGetStale", params: ["c1", "h1"], p: (_, c) => c.cachedPath === "h2" && c.cacheGen === 1 },
      { a: "WebhookPost404First", params: ["c1"], p: (_, c) => c.post404Count.c1 === 1 },
      {
        a: "RefreshReuseCache",
        params: ["c1"],
        p: (_, c) => c.getCount.c1 === 1 && c.refreshCount.c1 === 1 && c.usedPath.c1 === "h2",
      },
      { a: "WebhookPostOK", params: ["c1"], p: (_, c) => c.postCount.c1 === 2 },
      { a: "FinishNotify", params: ["c1"], p: (_, c) => c.result.c1 === "ok" && c.warning.c1 === "none" },
    ],
    [
      { a: "CompleteGetStore", params: ["c1", "h1"] },
      { a: "BeginRefreshInvalidateGet" },
      { a: "WebhookPost404Terminal" },
    ],
    { cachedPath: "h2", cacheGen: 1, everCachedH2: true, phase: { c1: "Done", c2: "Done" } }
  );
  checkFluxTrace(
    tracesDir,
    "flux_02_path_rotation_404_single_retry.ndjson",
    [
      { a: "CompleteGetStore", params: ["c1", "h1"], p: (_, c) => c.cachedPath === "h1" && c.cacheGen === 1 },
      { a: "FinishNotify", params: ["c1"], p: (_, c) => c.result.c1 === "ok" },
      { a: "RotateReceiver", p: (_, c) => c.k8sPath === "h2" },
      { a: "ResolveCacheHit", params: ["c2"] },
      { a: "WebhookPost404First", params: ["c2"] },
      {
        a: "BeginRefreshInvalidateGet",
        params: ["c2"],
        p: (_, c) => c.cachedPath === "empty" && c.cacheGen === 2 && c.refreshCount.c2 === 1,
      },
      {
        a: "CompleteGetStore",
        params: ["c2", "h2"],
        p: (_, c) => c.cachedPath === "h2" && c.cacheGen === 3 && c.everCachedH2 === true,
      },
      { a: "WebhookPostOK", params: ["c2"], p: (_, c) => c.postCount.c2 === 2 },
      { a: "FinishNotify", params: ["c2"], p: (_, c) => c.result.c2 === "ok" && c.warning.c2 === "none" },
    ],
    [{ a: "WebhookPost404Terminal" }],
    { cachedPath: "h2", cacheGen: 3, everCachedH2: true, phase: { c1: "Done", c2: "Done" } }
  );
  checkFluxTrace(
    tracesDir,
    "flux_03_double_404_failure.ndjson",
    [
      { a: "PrimaryPatchFail", params: ["c1", 1] },
      { a: "CompleteGetStore", params: ["c1", "h1"] },
      { a: "WebhookPost404First", params: ["c1"] },
      { a: "BeginRefreshInvalidateGet", params: ["c1"] },
      { a: "RotateReceiver" },
      { a: "CompleteGetStore", params: ["c1", "h2"] },
      {
        a: "WebhookPost404Terminal",
        params: ["c1"],
        p: (_, c) => c.postCount.c1 === 2 && c.post404Count.c1 === 2 && c.refreshCount.c1 === 1,
      },
      { a: "FinishNotify", params: ["c1"], p: (_, c) => c.result.c1 === "err_joined" && c.errToken.c1 === "joined_safe" },
      { a: "PrimaryPatchOK", params: ["c2"] },
      { a: "ResolveCacheHit", params: ["c2"] },
      { a: "WebhookPost404First", params: ["c2"] },
      { a: "BeginRefreshInvalidateGet", params: ["c2"] },
      { a: "CompleteGetStore", params: ["c2", "h2"] },
      {
        a: "WebhookPost404Terminal",
        params: ["c2"],
        p: (_, c) => c.postCount.c2 === 2 && c.post404Count.c2 === 2 && c.refreshCount.c2 === 1,
      },
      {
        a: "FinishNotify",
        params: ["c2"],
        p: (_, c) => c.result.c2 === "ok" && c.warning.c2 === "secondary_warn" && c.warnToken.c2 === "webhook_status_404",
      },
    ],
    [],
    { cachedPath: "h2", cacheGen: 5, phase: { c1: "Done", c2: "Done" } }
  );
  checkFluxTrace(
    tracesDir,
    "flux_04_dual_path_failure_redacted.ndjson",
    [
      { a: "PrimaryPatchFail", params: ["c1", 2] },
      { a: "CompleteGetStore", params: ["c1", "h1"] },
      { a: "WebhookPostErr", params: ["c1"], p: (_, c) => c.lastSecErr.c1 === "webhook_transport_redacted" },
      { a: "FinishNotify", params: ["c1"], p: (_, c) => c.result.c1 === "err_joined" && c.errToken.c1 === "joined_safe" },
      { a: "PrimaryPatchOK", params: ["c2"] },
      { a: "ResolveCacheHit", params: ["c2"] },
      { a: "WebhookPostErr", params: ["c2"], p: (_, c) => c.lastSecErr.c2 === "webhook_transport_redacted" },
      {
        a: "FinishNotify",
        params: ["c2"],
        p: (_, c) =>
          c.result.c2 === "ok" && c.warning.c2 === "secondary_warn" && c.warnToken.c2 === "webhook_transport_redacted",
      },
    ],
    [{ a: "WebhookPost404First" }, { a: "BeginRefreshInvalidateGet" }],
    { cachedPath: "h1", cacheGen: 1, phase: { c1: "Done", c2: "Done" } }
  );
  checkFluxTrace(
    tracesDir,
    "flux_05_core_only_skip.ndjson",
    [
      {
        a: "StartCoreOnlySkip",
        params: ["c1"],
        p: (_, c) => c.patchCount.c1 === 0 && c.getCount.c1 === 0 && c.postCount.c1 === 0 && c.result.c1 === "ok",
      },
      {
        a: "StartCoreOnlySkip",
        params: ["c2"],
        p: (_, c) => c.patchCount.c2 === 0 && c.getCount.c2 === 0 && c.postCount.c2 === 0 && c.result.c2 === "ok",
      },
    ],
    [{ a: "StartTenantNotify" }, { a: "PrimaryPatchOK" }, { a: "BeginGet" }, { a: "BeginStaticPost" }],
    { cachedPath: "empty", cacheGen: 0, phase: { c1: "Done", c2: "Done" } }
  );
  checkFluxTrace(
    tracesDir,
    "flux_06_primary_slow_fail_secondary_ok.ndjson",
    [
      { a: "PrimaryPatchSubTimeout", params: ["c1", 1], p: (_, c) => c.priOutcome.c1 === "SubTimeout" },
      { a: "CompleteGetStore", params: ["c1", "h1"] },
      { a: "WebhookPostOK", params: ["c1"] },
      {
        a: "FinishNotify",
        params: ["c1"],
        p: (_, c) => c.result.c1 === "ok" && c.warning.c1 === "primary_warn" && c.warnToken.c1 === "patch_timeout",
      },
      { a: "PrimaryPatchFail", params: ["c2", 2] },
      { a: "ResolveCacheHit", params: ["c2"] },
      { a: "WebhookPostOK", params: ["c2"] },
      {
        a: "FinishNotify",
        params: ["c2"],
        p: (_, c) => c.result.c2 === "ok" && c.warning.c2 === "primary_warn" && c.warnToken.c2 === "patch_err",
      },
    ],
    [],
    { cachedPath: "h1", cacheGen: 1, phase: { c1: "Done", c2: "Done" } }
  );
  checkFluxTrace(
    tracesDir,
    "flux_07_static_webhook_redaction_dual_path.ndjson",
    [
      { a: "PrimaryPatchOK", params: ["c1"] },
      { a: "BeginStaticPost", params: ["c1"] },
      { a: "WebhookPostErr", params: ["c1"] },
      {
        a: "FinishNotify",
        params: ["c1"],
        p: (_, c) =>
          c.result.c1 === "ok" && c.warning.c1 === "secondary_warn" && c.warnToken.c1 === "webhook_transport_redacted",
      },
      { a: "PrimaryPatchFail", params: ["c2", 1] },
      { a: "BeginStaticPost", params: ["c2"] },
      {
        a: "WebhookPost404Terminal",
        params: ["c2"],
        p: (_, c) => c.getCount.c2 === 0 && c.postCount.c2 === 1,
      },
      { a: "FinishNotify", params: ["c2"], p: (_, c) => c.result.c2 === "err_joined" && c.errToken.c2 === "joined_safe" },
    ],
    [{ a: "BeginGet" }, { a: "WebhookPost404First" }, { a: "BeginRefreshInvalidateGet" }],
    { webhookMode: "static", cachedPath: "empty", cacheGen: 0, phase: { c1: "Done", c2: "Done" } }
  );
  console.log("ALL_FLUX_TRACE_CHECKS_OK");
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
  runFluxChecks(parseTracesDirArg(process.argv.slice(2)));
}
