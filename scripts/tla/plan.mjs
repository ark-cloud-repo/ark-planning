import { execFileSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const TOP_LEVEL_KEYS = new Set(["schemaVersion", "everystateVersion", "suites"]);
const SUITE_KEYS = new Set(["id", "tla", "cfg", "traces", "traceCheck"]);
const ID_PATTERN = /^[a-z0-9][a-z0-9-]*$/;
const VERSION_PATTERN = /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/;
const FILE_NAME_PATTERN = /^[A-Za-z0-9._-]+$/;

function assertExactKeys(obj, allowed, label) {
  if (!obj || typeof obj !== "object" || Array.isArray(obj)) {
    throw new Error(`${label} must be an object`);
  }
  for (const key of Object.keys(obj)) {
    if (!allowed.has(key)) {
      throw new Error(`${label} contains unsupported field "${key}"`);
    }
  }
}

export function stripTlaComments(source) {
  let out = "";
  let i = 0;
  let blockDepth = 0;
  let inLineComment = false;
  let inString = false;

  while (i < source.length) {
    const ch = source[i];
    const next = i + 1 < source.length ? source[i + 1] : "";

    if (inLineComment) {
      if (ch === "\n") {
        inLineComment = false;
        out += "\n";
      } else {
        out += " ";
      }
      i++;
      continue;
    }

    if (blockDepth > 0) {
      if (ch === "(" && next === "*") {
        blockDepth++;
        out += "  ";
        i += 2;
        continue;
      }
      if (ch === "*" && next === ")") {
        blockDepth--;
        out += "  ";
        i += 2;
        continue;
      }
      out += ch === "\n" ? "\n" : " ";
      i++;
      continue;
    }

    if (inString) {
      if (ch === "\\" && i + 1 < source.length) {
        out += "  ";
        i += 2;
        continue;
      }
      if (ch === "\"") {
        inString = false;
        out += "\"";
        i++;
        continue;
      }
      out += ch === "\n" ? "\n" : " ";
      i++;
      continue;
    }

    if (ch === "\"") {
      inString = true;
      out += "\"";
      i++;
      continue;
    }

    if (ch === "\\" && next === "*") {
      inLineComment = true;
      out += "  ";
      i += 2;
      continue;
    }

    if (ch === "(" && next === "*") {
      blockDepth = 1;
      out += "  ";
      i += 2;
      continue;
    }

    out += ch;
    i++;
  }

  return out;
}

export function extractTlaDependencies(tlaDir, entryFile) {
  const seenFiles = new Set();
  const stack = [entryFile];

  while (stack.length > 0) {
    const curFile = stack.pop();
    const relRepoPath = `specs/tla/${curFile}`;
    if (seenFiles.has(relRepoPath)) {
      continue;
    }
    seenFiles.add(relRepoPath);

    const fullPath = path.join(tlaDir, curFile);
    const cleaned = stripTlaComments(fs.readFileSync(fullPath, "utf8"));

    const extendsRe = /\bEXTENDS\s+([A-Za-z_][A-Za-z0-9_]*(?:\s*,\s*[A-Za-z_][A-Za-z0-9_]*)*)/g;
    let m;
    while ((m = extendsRe.exec(cleaned)) !== null) {
      for (const rawMod of m[1].split(",")) {
        const modName = rawMod.trim();
        if (!modName) {
          continue;
        }
        const candidate = `${modName}.tla`;
        if (fs.existsSync(path.join(tlaDir, candidate))) {
          stack.push(candidate);
        }
      }
    }

    const instanceRe = /\bINSTANCE\s+([A-Za-z_][A-Za-z0-9_]*)/g;
    while ((m = instanceRe.exec(cleaned)) !== null) {
      const modName = m[1].trim();
      if (!modName) {
        continue;
      }
      const candidate = `${modName}.tla`;
      if (fs.existsSync(path.join(tlaDir, candidate))) {
        stack.push(candidate);
      }
    }
  }

  return Array.from(seenFiles).sort();
}

function walkFiles(dir, prefix = "") {
  if (!fs.existsSync(dir)) {
    return [];
  }
  const entries = fs.readdirSync(dir, { withFileTypes: true });
  const files = [];
  for (const entry of entries) {
    const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      files.push(...walkFiles(full, rel));
    } else if (entry.isFile()) {
      files.push(rel);
    } else {
      throw new Error(`Unsupported filesystem entry under ${dir}: ${rel}`);
    }
  }
  return files;
}

export function computeModelHash(repoRoot, everystateVersion, suite, tlaDeps) {
  const hash = crypto.createHash("sha256");
  const feed = (tag, buf) => {
    hash.update(tag);
    hash.update("\0");
    hash.update(String(buf.length));
    hash.update("\0");
    hash.update(buf);
    hash.update("\0");
  };

  feed("prefix", Buffer.from("tla-model-v1"));
  feed("everystateVersion", Buffer.from(everystateVersion));
  feed("id", Buffer.from(suite.id));
  feed("tla", Buffer.from(suite.tla));
  feed("cfg", Buffer.from(suite.cfg));

  for (const depPath of tlaDeps) {
    feed(`dep:${depPath}`, fs.readFileSync(path.join(repoRoot, depPath)));
  }

  const cfgRepoPath = `specs/tla/${suite.cfg}`;
  feed(`cfg:${cfgRepoPath}`, fs.readFileSync(path.join(repoRoot, cfgRepoPath)));

  const runnerRepoPath = "scripts/tla/run-suite.mjs";
  feed(`runner:${runnerRepoPath}`, fs.readFileSync(path.join(repoRoot, runnerRepoPath)));

  return hash.digest("hex");
}

function validateManifestObject(rawManifest, repoRoot) {
  assertExactKeys(rawManifest, TOP_LEVEL_KEYS, "manifest");
  if (rawManifest.schemaVersion !== 1) {
    throw new Error(`manifest.schemaVersion must be 1, got ${rawManifest.schemaVersion}`);
  }
  if (typeof rawManifest.everystateVersion !== "string" || !VERSION_PATTERN.test(rawManifest.everystateVersion)) {
    throw new Error(`manifest.everystateVersion invalid: ${rawManifest.everystateVersion}`);
  }
  if (!Array.isArray(rawManifest.suites) || rawManifest.suites.length === 0) {
    throw new Error("manifest.suites must be a non-empty array");
  }

  const tlaDir = path.join(repoRoot, "specs/tla");
  const seenIds = new Set();
  const seenPairs = new Set();
  const referencedTlaFiles = new Set();
  const referencedCfgFiles = new Set();
  const referencedTraceFiles = new Set();
  const referencedCheckFiles = new Set();

  const normalizedSuites = rawManifest.suites.map((suite, idx) => {
    const label = `manifest.suites[${idx}]`;
    assertExactKeys(suite, SUITE_KEYS, label);

    if (typeof suite.id !== "string" || !ID_PATTERN.test(suite.id)) {
      throw new Error(`${label}.id invalid: ${suite.id}`);
    }
    if (seenIds.has(suite.id)) {
      throw new Error(`Duplicate suite id: ${suite.id}`);
    }
    seenIds.add(suite.id);

    if (
      typeof suite.tla !== "string" ||
      !suite.tla.endsWith(".tla") ||
      !FILE_NAME_PATTERN.test(suite.tla)
    ) {
      throw new Error(`${label}.tla invalid: ${suite.tla}`);
    }
    const tlaFullPath = path.join(tlaDir, suite.tla);
    if (!fs.existsSync(tlaFullPath) || !fs.statSync(tlaFullPath).isFile()) {
      throw new Error(`${label}.tla missing: ${suite.tla}`);
    }

    if (
      typeof suite.cfg !== "string" ||
      !suite.cfg.endsWith(".cfg") ||
      !FILE_NAME_PATTERN.test(suite.cfg)
    ) {
      throw new Error(`${label}.cfg invalid: ${suite.cfg}`);
    }
    const cfgFullPath = path.join(tlaDir, suite.cfg);
    if (!fs.existsSync(cfgFullPath) || !fs.statSync(cfgFullPath).isFile()) {
      throw new Error(`${label}.cfg missing: ${suite.cfg}`);
    }

    const pairKey = `${suite.tla}\0${suite.cfg}`;
    if (seenPairs.has(pairKey)) {
      throw new Error(`Duplicate (tla, cfg) suite entry: ${suite.tla} / ${suite.cfg}`);
    }
    seenPairs.add(pairKey);
    referencedCfgFiles.add(suite.cfg);

    if (!Array.isArray(suite.traces)) {
      throw new Error(`${label}.traces must be an array`);
    }
    const seenSuiteTraces = new Set();
    const traceRepoPaths = [];
    for (const traceRel of suite.traces) {
      if (typeof traceRel !== "string" || !traceRel.startsWith("traces/") || !traceRel.endsWith(".ndjson")) {
        throw new Error(`${label}.traces entry invalid: ${traceRel}`);
      }
      const traceBase = traceRel.slice("traces/".length);
      if (!FILE_NAME_PATTERN.test(traceBase)) {
        throw new Error(`${label}.traces entry invalid path: ${traceRel}`);
      }
      if (seenSuiteTraces.has(traceRel)) {
        throw new Error(`${label}.traces contains duplicate entry: ${traceRel}`);
      }
      seenSuiteTraces.add(traceRel);
      const traceFull = path.join(tlaDir, traceRel);
      if (!fs.existsSync(traceFull) || !fs.statSync(traceFull).isFile()) {
        throw new Error(`${label}.traces missing file: ${traceRel}`);
      }
      const repoTracePath = `specs/tla/${traceRel}`;
      referencedTraceFiles.add(repoTracePath);
      traceRepoPaths.push(repoTracePath);
    }

    let traceCheck = null;
    if (suite.traceCheck !== undefined) {
      if (
        typeof suite.traceCheck !== "string" ||
        !suite.traceCheck.startsWith("scripts/tla/checks/") ||
        !suite.traceCheck.endsWith(".mjs")
      ) {
        throw new Error(`${label}.traceCheck invalid: ${suite.traceCheck}`);
      }
      const checkBase = suite.traceCheck.slice("scripts/tla/checks/".length);
      if (!FILE_NAME_PATTERN.test(checkBase)) {
        throw new Error(`${label}.traceCheck invalid filename: ${suite.traceCheck}`);
      }
      const checkFull = path.join(repoRoot, suite.traceCheck);
      if (!fs.existsSync(checkFull) || !fs.statSync(checkFull).isFile()) {
        throw new Error(`${label}.traceCheck missing file: ${suite.traceCheck}`);
      }
      traceCheck = suite.traceCheck;
      referencedCheckFiles.add(traceCheck);
    }

    const tlaDeps = extractTlaDependencies(tlaDir, suite.tla);
    for (const dep of tlaDeps) {
      referencedTlaFiles.add(dep);
    }

    const modelHash = computeModelHash(repoRoot, rawManifest.everystateVersion, suite, tlaDeps);

    return {
      id: suite.id,
      tla: suite.tla,
      cfg: suite.cfg,
      traces: [...suite.traces],
      traceRepoPaths,
      traceCheck,
      tlaDeps,
      modelHash,
    };
  });

  const diskTlaFiles = walkFiles(tlaDir);
  for (const rel of diskTlaFiles) {
    if (rel.endsWith(".tla")) {
      if (rel.includes("/")) {
        throw new Error(`Nested .tla file outside specs/tla/: specs/tla/${rel}`);
      }
      const repoRel = `specs/tla/${rel}`;
      if (!referencedTlaFiles.has(repoRel)) {
        throw new Error(`Unregistered .tla file: ${repoRel}`);
      }
    } else if (rel.endsWith(".cfg")) {
      if (rel.includes("/")) {
        throw new Error(`Nested .cfg file outside specs/tla/: specs/tla/${rel}`);
      }
      if (!referencedCfgFiles.has(rel)) {
        throw new Error(`Unregistered .cfg file: specs/tla/${rel}`);
      }
    } else if (rel.endsWith(".ndjson")) {
      if (!rel.startsWith("traces/") || rel.slice("traces/".length).includes("/")) {
        throw new Error(`Trace file outside specs/tla/traces/: specs/tla/${rel}`);
      }
      const repoRel = `specs/tla/${rel}`;
      if (!referencedTraceFiles.has(repoRel)) {
        throw new Error(`Unregistered trace file: ${repoRel}`);
      }
    }
  }

  const checksDir = path.join(repoRoot, "scripts/tla/checks");
  for (const rel of walkFiles(checksDir)) {
    const repoRel = `scripts/tla/checks/${rel}`;
    if (!referencedCheckFiles.has(repoRel)) {
      throw new Error(`Unregistered trace check script: ${repoRel}`);
    }
  }

  return {
    schemaVersion: rawManifest.schemaVersion,
    everystateVersion: rawManifest.everystateVersion,
    suites: normalizedSuites,
  };
}

export function loadAndValidateManifest(repoRoot) {
  const manifestPath = path.join(repoRoot, "specs/tla/manifest.json");
  if (!fs.existsSync(manifestPath)) {
    throw new Error(`Missing manifest: ${manifestPath}`);
  }
  const raw = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
  return validateManifestObject(raw, repoRoot);
}

function fullPlan(manifest, reason, saveCache) {
  return {
    mode: "full",
    reason,
    everystateVersion: manifest.everystateVersion,
    hasSuites: manifest.suites.length > 0,
    suites: manifest.suites.map((suite) => ({
      id: suite.id,
      tla: suite.tla,
      cfg: suite.cfg,
      modelHash: suite.modelHash,
      runModel: true,
      runTraces: true,
      allowCache: false,
      saveCache,
    })),
  };
}

function readManifestFromGit(repoRoot, ref) {
  try {
    const out = execFileSync("git", ["-C", repoRoot, "show", `${ref}:specs/tla/manifest.json`], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    });
    return JSON.parse(out);
  } catch {
    return null;
  }
}

function sameStringArray(a, b) {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

export function computePlan({ repoRoot, eventName, baseRef, headRef = "HEAD" }) {
  const resolvedRoot = path.resolve(repoRoot);
  const manifest = loadAndValidateManifest(resolvedRoot);

  if (eventName !== "pull_request") {
    return fullPlan(manifest, `event:${eventName}`, eventName === "push");
  }

  if (!baseRef) {
    return fullPlan(manifest, "missing_base_ref", true);
  }

  let mergeBase;
  try {
    mergeBase = execFileSync("git", ["-C", resolvedRoot, "merge-base", baseRef, headRef], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    }).trim();
  } catch {
    return fullPlan(manifest, "merge_base_failed", true);
  }

  if (!mergeBase) {
    return fullPlan(manifest, "empty_merge_base", true);
  }

  let diffOut;
  try {
    diffOut = execFileSync(
      "git",
      ["-C", resolvedRoot, "diff", "--no-renames", "--name-only", "-z", mergeBase, headRef],
      { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }
    );
  } catch {
    return fullPlan(manifest, "git_diff_failed", true);
  }

  const changedFiles = diffOut.split("\0").filter(Boolean);
  if (changedFiles.length === 0) {
    return {
      mode: "incremental",
      reason: "no_changes",
      everystateVersion: manifest.everystateVersion,
      hasSuites: false,
      suites: [],
    };
  }

  for (const file of changedFiles) {
    if (file.startsWith(".github/workflows/")) {
      return fullPlan(manifest, `global_trigger:${file}`, true);
    }
    if (
      file.startsWith("scripts/tla/") &&
      file !== "scripts/tla/test.mjs" &&
      !file.startsWith("scripts/tla/checks/")
    ) {
      return fullPlan(manifest, `global_trigger:${file}`, true);
    }
  }

  const selection = new Map();
  const markSuite = (id, needModel, needTraces) => {
    const prev = selection.get(id) || { runModel: false, runTraces: false };
    selection.set(id, {
      runModel: prev.runModel || needModel,
      runTraces: prev.runTraces || needTraces,
    });
  };

  const suiteByCfgPath = new Map();
  const suitesByTlaDep = new Map();
  const suitesByTracePath = new Map();
  const suitesByTraceCheck = new Map();
  const suiteById = new Map();

  for (const suite of manifest.suites) {
    suiteById.set(suite.id, suite);
    suiteByCfgPath.set(`specs/tla/${suite.cfg}`, suite.id);

    for (const dep of suite.tlaDeps) {
      if (!suitesByTlaDep.has(dep)) {
        suitesByTlaDep.set(dep, []);
      }
      suitesByTlaDep.get(dep).push(suite.id);
    }

    for (const traceRepoPath of suite.traceRepoPaths) {
      if (!suitesByTracePath.has(traceRepoPath)) {
        suitesByTracePath.set(traceRepoPath, []);
      }
      suitesByTracePath.get(traceRepoPath).push(suite.id);
    }

    if (suite.traceCheck) {
      if (!suitesByTraceCheck.has(suite.traceCheck)) {
        suitesByTraceCheck.set(suite.traceCheck, []);
      }
      suitesByTraceCheck.get(suite.traceCheck).push(suite.id);
    }
  }

  for (const file of changedFiles) {
    if (file === "specs/tla/manifest.json") {
      const baseManifest = readManifestFromGit(resolvedRoot, mergeBase);
      if (!baseManifest || typeof baseManifest !== "object" || !Array.isArray(baseManifest.suites)) {
        return fullPlan(manifest, "manifest_base_unavailable", true);
      }
      if (
        baseManifest.schemaVersion !== manifest.schemaVersion ||
        baseManifest.everystateVersion !== manifest.everystateVersion
      ) {
        return fullPlan(manifest, "manifest_global_field_changed", true);
      }

      const baseSuiteById = new Map();
      for (const s of baseManifest.suites) {
        if (!s || typeof s.id !== "string") {
          return fullPlan(manifest, "manifest_base_invalid", true);
        }
        baseSuiteById.set(s.id, s);
      }

      for (const cur of manifest.suites) {
        const prev = baseSuiteById.get(cur.id);
        if (!prev) {
          markSuite(cur.id, true, true);
          continue;
        }
        if (prev.tla !== cur.tla || prev.cfg !== cur.cfg) {
          markSuite(cur.id, true, true);
          continue;
        }
        const prevTraces = Array.isArray(prev.traces) ? prev.traces : [];
        const prevCheck = prev.traceCheck ?? null;
        if (!sameStringArray(prevTraces, cur.traces) || prevCheck !== cur.traceCheck) {
          markSuite(cur.id, false, true);
        }
      }
      continue;
    }

    if (file.startsWith("scripts/tla/checks/")) {
      const ids = suitesByTraceCheck.get(file);
      if (ids) {
        for (const id of ids) {
          markSuite(id, false, true);
        }
      }
      continue;
    }

    if (file.startsWith("specs/tla/")) {
      if (file.endsWith(".md")) {
        continue;
      }
      const depIds = suitesByTlaDep.get(file);
      if (depIds) {
        for (const id of depIds) {
          markSuite(id, true, true);
        }
        continue;
      }
      const cfgId = suiteByCfgPath.get(file);
      if (cfgId) {
        markSuite(cfgId, true, true);
        continue;
      }
      const traceIds = suitesByTracePath.get(file);
      if (traceIds) {
        for (const id of traceIds) {
          markSuite(id, false, true);
        }
        continue;
      }
      if (fs.existsSync(path.join(resolvedRoot, file))) {
        return fullPlan(manifest, `unrecognized_tla_file:${file}`, true);
      }
    }
  }

  const selectedSuites = [];
  for (const suite of manifest.suites) {
    const flags = selection.get(suite.id);
    if (!flags || (!flags.runModel && !flags.runTraces)) {
      continue;
    }
    selectedSuites.push({
      id: suite.id,
      tla: suite.tla,
      cfg: suite.cfg,
      modelHash: suite.modelHash,
      runModel: flags.runModel,
      runTraces: flags.runTraces,
      allowCache: true,
      saveCache: true,
    });
  }

  return {
    mode: "incremental",
    reason: selectedSuites.length > 0 ? "diff_matched" : "no_tla_changes",
    everystateVersion: manifest.everystateVersion,
    hasSuites: selectedSuites.length > 0,
    suites: selectedSuites,
  };
}

export function formatGithubOutputs(plan) {
  const matrixPayload = plan.hasSuites
    ? plan.suites
    : [
        {
          id: "_none",
          tla: "",
          cfg: "",
          modelHash: "",
          runModel: false,
          runTraces: false,
          allowCache: false,
          saveCache: false,
        },
      ];

  return [
    `has_suites=${plan.hasSuites ? "true" : "false"}`,
    `matrix=${JSON.stringify(matrixPayload)}`,
    `everystate_version=${plan.everystateVersion}`,
    `mode=${plan.mode}`,
    `reason=${plan.reason}`,
  ].join("\n") + "\n";
}

function parseCliArgs(argv) {
  const args = {
    event: "pull_request",
    base: "",
    head: "HEAD",
    repoRoot: process.cwd(),
    githubOutput: "",
  };
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    const next = argv[i + 1];
    if (flag === "--event" && next !== undefined) {
      args.event = next;
      i++;
    } else if (flag === "--base" && next !== undefined) {
      args.base = next;
      i++;
    } else if (flag === "--head" && next !== undefined) {
      args.head = next;
      i++;
    } else if (flag === "--repo-root" && next !== undefined) {
      args.repoRoot = next;
      i++;
    } else if (flag === "--github-output" && next !== undefined) {
      args.githubOutput = next;
      i++;
    } else {
      throw new Error(`Unknown or incomplete flag: ${flag}`);
    }
  }
  return args;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = parseCliArgs(process.argv.slice(2));
  const plan = computePlan({
    repoRoot: args.repoRoot,
    eventName: args.event,
    baseRef: args.base,
    headRef: args.head,
  });
  const ghOut = formatGithubOutputs(plan);
  if (args.githubOutput) {
    fs.appendFileSync(args.githubOutput, ghOut, "utf8");
  }
  console.log(JSON.stringify(plan, null, 2));
}
