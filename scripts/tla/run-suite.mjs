import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { loadAndValidateManifest } from "./plan.mjs";

export function verifyCacheReceipt(receiptPath, expected) {
  if (!fs.existsSync(receiptPath)) {
    return { valid: false, reason: "missing" };
  }
  let parsed;
  try {
    parsed = JSON.parse(fs.readFileSync(receiptPath, "utf8"));
  } catch {
    return { valid: false, reason: "invalid_json" };
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    return { valid: false, reason: "invalid_type" };
  }
  if (parsed.schemaVersion !== 1) {
    return { valid: false, reason: "schema_version_mismatch" };
  }
  if (parsed.everystateVersion !== expected.everystateVersion) {
    return { valid: false, reason: "everystate_version_mismatch" };
  }
  if (parsed.id !== expected.id) {
    return { valid: false, reason: "id_mismatch" };
  }
  if (parsed.tla !== expected.tla) {
    return { valid: false, reason: "tla_mismatch" };
  }
  if (parsed.cfg !== expected.cfg) {
    return { valid: false, reason: "cfg_mismatch" };
  }
  if (parsed.modelHash !== expected.modelHash) {
    return { valid: false, reason: "model_hash_mismatch" };
  }
  if (parsed.exitCode !== 0) {
    return { valid: false, reason: "nonzero_exit_code" };
  }
  return { valid: true, reason: "ok", receipt: parsed };
}

function writeReceiptAtomic(receiptPath, payload) {
  fs.mkdirSync(path.dirname(receiptPath), { recursive: true });
  const tmpPath = `${receiptPath}.tmp-${process.pid}`;
  fs.writeFileSync(tmpPath, JSON.stringify(payload, null, 2) + "\n", "utf8");
  fs.renameSync(tmpPath, receiptPath);
}

function removeReceiptIfPresent(receiptPath) {
  if (fs.existsSync(receiptPath)) {
    fs.unlinkSync(receiptPath);
  }
}

function assertEverystateVersion(expectedVersion) {
  const versionOut = execFileSync("everystate", ["--version"], {
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  }).trim();
  const prefix = `everystate ${expectedVersion}`;
  if (versionOut !== prefix && !versionOut.startsWith(`${prefix} `) && !versionOut.startsWith(`${prefix}\n`)) {
    throw new Error(`Unexpected everystate version "${versionOut}", expected "${prefix}"`);
  }
}

function parseBoolFlag(name, raw) {
  if (raw === "true") {
    return true;
  }
  if (raw === "false") {
    return false;
  }
  throw new Error(`Flag ${name} must be "true" or "false", got "${raw}"`);
}

function parseCliArgs(argv) {
  const raw = {};
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    const next = argv[i + 1];
    if (flag.startsWith("--") && next !== undefined) {
      raw[flag.slice(2)] = next;
      i++;
    } else {
      throw new Error(`Unknown or incomplete flag: ${flag}`);
    }
  }
  if (!raw.id) {
    throw new Error("--id is required");
  }
  if (!raw["expected-hash"]) {
    throw new Error("--expected-hash is required");
  }
  return {
    id: raw.id,
    runModel: parseBoolFlag("--run-model", raw["run-model"] ?? ""),
    runTraces: parseBoolFlag("--run-traces", raw["run-traces"] ?? ""),
    allowCache: parseBoolFlag("--allow-cache", raw["allow-cache"] ?? ""),
    expectedHash: raw["expected-hash"],
    cacheDir: raw["cache-dir"] || path.join(raw["repo-root"] || process.cwd(), ".tla-cache", raw.id),
    repoRoot: raw["repo-root"] || process.cwd(),
  };
}

export function runSuite(options) {
  const repoRoot = path.resolve(options.repoRoot);
  if (!options.runModel && !options.runTraces) {
    throw new Error("At least one of --run-model or --run-traces must be true");
  }

  const manifest = loadAndValidateManifest(repoRoot);
  const suite = manifest.suites.find((s) => s.id === options.id);
  if (!suite) {
    throw new Error(`Unknown suite id: ${options.id}`);
  }
  if (suite.modelHash !== options.expectedHash) {
    throw new Error(
      `Model hash mismatch for ${suite.id}: expected ${options.expectedHash}, computed ${suite.modelHash}`
    );
  }

  assertEverystateVersion(manifest.everystateVersion);

  const tlaDir = path.join(repoRoot, "specs/tla");
  const receiptPath = path.resolve(options.cacheDir, "receipt.json");
  let modelExecuted = false;
  let cacheHit = false;
  let tracesExecuted = 0;

  if (options.runModel) {
    const expectedReceipt = {
      everystateVersion: manifest.everystateVersion,
      id: suite.id,
      tla: suite.tla,
      cfg: suite.cfg,
      modelHash: suite.modelHash,
    };

    if (options.allowCache) {
      const check = verifyCacheReceipt(receiptPath, expectedReceipt);
      if (check.valid) {
        cacheHit = true;
        console.log(`CACHE_HIT ${suite.id} ${suite.modelHash}`);
      } else {
        console.log(`CACHE_INVALID ${suite.id} ${check.reason}`);
        removeReceiptIfPresent(receiptPath);
      }
    }

    if (!cacheHit) {
      const res = spawnSync("everystate", ["-workers", "auto", "-config", suite.cfg, suite.tla], {
        cwd: tlaDir,
        stdio: "inherit",
      });
      if (res.error) {
        removeReceiptIfPresent(receiptPath);
        throw res.error;
      }
      if (res.status !== 0) {
        removeReceiptIfPresent(receiptPath);
        const err = new Error(`everystate model check failed for ${suite.id} with exit ${res.status}`);
        err.exitCode = res.status ?? 1;
        throw err;
      }
      modelExecuted = true;
      writeReceiptAtomic(receiptPath, {
        schemaVersion: 1,
        everystateVersion: manifest.everystateVersion,
        id: suite.id,
        tla: suite.tla,
        cfg: suite.cfg,
        modelHash: suite.modelHash,
        exitCode: 0,
        verifiedAt: new Date().toISOString(),
      });
    }
  }

  if (options.runTraces) {
    for (const trace of suite.traces) {
      const res = spawnSync("everystate", ["conform", "-config", suite.cfg, "-trace", trace, suite.tla], {
        cwd: tlaDir,
        stdio: "inherit",
      });
      if (res.error) {
        throw res.error;
      }
      if (res.status !== 0) {
        const err = new Error(`everystate conform failed for ${suite.id} (${trace}) with exit ${res.status}`);
        err.exitCode = res.status ?? 1;
        throw err;
      }
      tracesExecuted++;
    }

    if (suite.traceCheck) {
      const checkScriptPath = path.resolve(repoRoot, suite.traceCheck);
      const res = spawnSync(process.execPath, [checkScriptPath], {
        cwd: tlaDir,
        stdio: "inherit",
      });
      if (res.error) {
        throw res.error;
      }
      if (res.status !== 0) {
        const err = new Error(`trace check failed for ${suite.id} (${suite.traceCheck}) with exit ${res.status}`);
        err.exitCode = res.status ?? 1;
        throw err;
      }
    }
  }

  return {
    id: suite.id,
    modelExecuted,
    cacheHit,
    tracesExecuted,
  };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const opts = parseCliArgs(process.argv.slice(2));
    runSuite(opts);
  } catch (err) {
    console.error(err.message || String(err));
    process.exit(typeof err.exitCode === "number" ? err.exitCode : 1);
  }
}
