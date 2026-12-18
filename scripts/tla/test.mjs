import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { runFluxChecks } from "./checks/flux.mjs";
import { runStorageDay2Checks } from "./checks/storage_day2.mjs";
import { runTlsBootChecks } from "./checks/tlsboot.mjs";
import { runUploadPackChecks } from "./checks/uploadpack.mjs";
import {
  computePlan,
  extractTlaDependencies,
  formatGithubOutputs,
  loadAndValidateManifest,
  stripTlaComments,
} from "./plan.mjs";
import { runSuite, verifyCacheReceipt } from "./run-suite.mjs";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");

function withTempDir(fn) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ark-tla-ci-test-"));
  try {
    return fn(dir);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

function copyTree(src, dst) {
  fs.cpSync(src, dst, { recursive: true });
}

function writeFile(filePath, content) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  fs.writeFileSync(filePath, content, "utf8");
}

function git(cwd, ...args) {
  return execFileSync("git", ["-C", cwd, ...args], {
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  }).trim();
}

function initGitRepoFromWorktree(dstDir) {
  copyTree(path.join(REPO_ROOT, ".github"), path.join(dstDir, ".github"));
  copyTree(path.join(REPO_ROOT, "specs"), path.join(dstDir, "specs"));
  copyTree(path.join(REPO_ROOT, "scripts"), path.join(dstDir, "scripts"));
  writeFile(path.join(dstDir, "README.md"), "# Test Planning\n");
  git(dstDir, "init", "-b", "main");
  git(dstDir, "config", "user.name", "Test User");
  git(dstDir, "config", "user.email", "test@example.com");
  git(dstDir, "add", "-A");
  git(dstDir, "commit", "-m", "base");
}

function testRealManifest() {
  const manifest = loadAndValidateManifest(REPO_ROOT);
  assert.equal(manifest.schemaVersion, 1);
  assert.equal(manifest.everystateVersion, "0.4.6");
  const totalTraces = manifest.suites.reduce((sum, s) => sum + s.traces.length, 0);
  assert.equal(manifest.suites.length, 16);
  assert.equal(totalTraces, 85);
  const uploadSuite = manifest.suites.find((s) => s.id === "upload-pack-budget");
  assert.equal(uploadSuite.traceCheck, "scripts/tla/checks/uploadpack.mjs");
  const bootSuite = manifest.suites.find((s) => s.id === "tls-bootstrap-sync");
  assert.equal(bootSuite.traceCheck, "scripts/tla/checks/tlsboot.mjs");
  const fluxSuite = manifest.suites.find((s) => s.id === "flux-webhook-refresh");
  assert.equal(fluxSuite.traceCheck, "scripts/tla/checks/flux.mjs");
  const storageSuite = manifest.suites.find((s) => s.id === "storage-day2");
  assert.equal(storageSuite.traceCheck, "scripts/tla/checks/storage_day2.mjs");
}

function testCompletenessNegativeFixtures() {
  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo1");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));
    writeFile(path.join(repo, "specs/tla/Extra.tla"), "---- MODULE Extra ----\n====\n");
    assert.throws(() => loadAndValidateManifest(repo), /Unregistered \.tla file/);
  });

  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo2");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));
    writeFile(path.join(repo, "specs/tla/Extra.cfg"), "SPECIFICATION Spec\n");
    assert.throws(() => loadAndValidateManifest(repo), /Unregistered \.cfg file/);
  });

  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo3");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));
    writeFile(path.join(repo, "specs/tla/traces/orphan.ndjson"), "{}\n");
    assert.throws(() => loadAndValidateManifest(repo), /Unregistered trace file/);
  });

  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo4");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));
    writeFile(path.join(repo, "scripts/tla/checks/orphan.mjs"), "export {};\n");
    assert.throws(() => loadAndValidateManifest(repo), /Unregistered trace check script/);
  });

  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo5");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));
    const mPath = path.join(repo, "specs/tla/manifest.json");
    const m = JSON.parse(fs.readFileSync(mPath, "utf8"));
    m.suites.push({ ...m.suites[0] });
    writeFile(mPath, JSON.stringify(m));
    assert.throws(() => loadAndValidateManifest(repo), /Duplicate suite id/);
  });

  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo6");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));
    const mPath = path.join(repo, "specs/tla/manifest.json");
    const m = JSON.parse(fs.readFileSync(mPath, "utf8"));
    m.suites.push({ ...m.suites[0], id: "bootstrap-dag-dup" });
    writeFile(mPath, JSON.stringify(m));
    assert.throws(() => loadAndValidateManifest(repo), /Duplicate \(tla, cfg\)/);
  });

  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo7");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));
    const mPath = path.join(repo, "specs/tla/manifest.json");
    const m = JSON.parse(fs.readFileSync(mPath, "utf8"));
    m.extra = true;
    writeFile(mPath, JSON.stringify(m));
    assert.throws(() => loadAndValidateManifest(repo), /unsupported field/);
  });

  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo8");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));
    const mPath = path.join(repo, "specs/tla/manifest.json");
    const m = JSON.parse(fs.readFileSync(mPath, "utf8"));
    m.suites[0].tla = "../foo.tla";
    writeFile(mPath, JSON.stringify(m));
    assert.throws(() => loadAndValidateManifest(repo), /\.tla invalid/);
  });

  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo9");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));
    const mPath = path.join(repo, "specs/tla/manifest.json");
    const m = JSON.parse(fs.readFileSync(mPath, "utf8"));
    m.suites[0].id = "_none";
    writeFile(mPath, JSON.stringify(m));
    assert.throws(() => loadAndValidateManifest(repo), /\.id invalid/);
  });
}

function testTlaCommentAndDependencyParsing() {
  withTempDir((tmp) => {
    const tlaDir = path.join(tmp, "specs/tla");
    writeFile(
      path.join(tlaDir, "Main.tla"),
      [
        "---- MODULE Main ----",
        "\\* EXTENDS FakeCommented",
        "(* nested (* EXTENDS AlsoFake *) still comment *)",
        "EXTENDS Naturals,",
        "  SharedA",
        "S == \"\\\\* not a comment (* *) EXTENDS FakeInStr\"",
        "LOCAL INSTANCE SharedB",
        "====",
      ].join("\n")
    );
    writeFile(
      path.join(tlaDir, "SharedA.tla"),
      ["---- MODULE SharedA ----", "INSTANCE SharedC", "===="].join("\n")
    );
    writeFile(
      path.join(tlaDir, "SharedB.tla"),
      ["---- MODULE SharedB ----", "EXTENDS Main", "===="].join("\n")
    );
    writeFile(path.join(tlaDir, "SharedC.tla"), "---- MODULE SharedC ----\n====\n");

    const cleaned = stripTlaComments(fs.readFileSync(path.join(tlaDir, "Main.tla"), "utf8"));
    assert.equal(cleaned.includes("FakeCommented"), false);
    assert.equal(cleaned.includes("AlsoFake"), false);
    assert.equal(cleaned.includes("SharedA"), true);

    const deps = extractTlaDependencies(tlaDir, "Main.tla");
    assert.deepEqual(deps, [
      "specs/tla/Main.tla",
      "specs/tla/SharedA.tla",
      "specs/tla/SharedB.tla",
      "specs/tla/SharedC.tla",
    ]);
  });
}

function assertAllChangedModelHashesSelected(beforeManifest, afterManifest, plan) {
  const beforeById = new Map(beforeManifest.suites.map((s) => [s.id, s]));
  const selectedById = new Map(plan.suites.map((s) => [s.id, s]));
  for (const afterSuite of afterManifest.suites) {
    const beforeSuite = beforeById.get(afterSuite.id);
    if (!beforeSuite || beforeSuite.modelHash === afterSuite.modelHash) {
      continue;
    }
    const chosen = selectedById.get(afterSuite.id);
    assert.ok(chosen, `Suite ${afterSuite.id} modelHash changed but was not selected in plan`);
    assert.equal(chosen.runModel, true, `Suite ${afterSuite.id} modelHash changed but runModel=false`);
  }
}

function testGitIncrementalPlanning() {
  withTempDir((tmp) => {
    const repo = path.join(tmp, "gitrepo");
    initGitRepoFromWorktree(repo);
    const mainManifest = loadAndValidateManifest(repo);

    const makeBranch = (name, mutateFn) => {
      git(repo, "checkout", "-b", name, "main");
      mutateFn();
      git(repo, "add", "-A");
      git(repo, "commit", "-m", name);
      return computePlan({ repoRoot: repo, eventName: "pull_request", baseRef: "main" });
    };

    const docsPlan = makeBranch("docs-only", () => {
      writeFile(path.join(repo, "README.md"), "# Updated\n");
      writeFile(path.join(repo, "specs/tla/InformerRuntimeOwnership_TRACE_SCHEMA.md"), "doc\n");
    });
    assert.equal(docsPlan.mode, "incremental");
    assert.equal(docsPlan.hasSuites, false);
    assert.equal(docsPlan.suites.length, 0);
    const ghOutDocs = formatGithubOutputs(docsPlan);
    assert.equal(ghOutDocs.includes("has_suites=false"), true);
    assert.equal(ghOutDocs.includes('"_none"'), true);

    const cfgPlan = makeBranch("cfg-edit", () => {
      fs.appendFileSync(path.join(repo, "specs/tla/StagedTransaction3Tx.cfg"), "\n");
    });
    assert.equal(cfgPlan.mode, "incremental");
    assert.deepEqual(
      cfgPlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces, allowCache: s.allowCache })),
      [{ id: "staged-transaction-3tx", runModel: true, runTraces: true, allowCache: true }]
    );
    assertAllChangedModelHashesSelected(mainManifest, loadAndValidateManifest(repo), cfgPlan);

    const tlaPlan = makeBranch("shared-tla-edit", () => {
      fs.appendFileSync(path.join(repo, "specs/tla/StagedTransaction.tla"), "\n");
    });
    assert.equal(tlaPlan.mode, "incremental");
    assert.deepEqual(
      tlaPlan.suites.map((s) => s.id),
      ["staged-transaction", "staged-transaction-overlap-3ip", "staged-transaction-3tx"]
    );
    assert.equal(tlaPlan.suites.every((s) => s.runModel && s.runTraces && s.allowCache), true);
    assertAllChangedModelHashesSelected(mainManifest, loadAndValidateManifest(repo), tlaPlan);

    const tracePlan = makeBranch("trace-edit", () => {
      fs.appendFileSync(path.join(repo, "specs/tla/traces/informer_01_same_gen_replacement_launcher_first.ndjson"), "");
      const p = path.join(repo, "specs/tla/traces/informer_01_same_gen_replacement_launcher_first.ndjson");
      fs.writeFileSync(p, fs.readFileSync(p, "utf8") + "\n", "utf8");
    });
    assert.equal(tracePlan.mode, "incremental");
    assert.deepEqual(
      tracePlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces })),
      [{ id: "informer-runtime-ownership", runModel: false, runTraces: true }]
    );

    const checkPlan = makeBranch("check-edit", () => {
      fs.appendFileSync(path.join(repo, "scripts/tla/checks/uploadpack.mjs"), "\n");
    });
    assert.equal(checkPlan.mode, "incremental");
    assert.deepEqual(
      checkPlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces })),
      [{ id: "upload-pack-budget", runModel: false, runTraces: true }]
    );

    const fluxCheckPlan = makeBranch("flux-check-edit", () => {
      fs.appendFileSync(path.join(repo, "scripts/tla/checks/flux.mjs"), "\n");
    });
    assert.equal(fluxCheckPlan.mode, "incremental");
    assert.deepEqual(
      fluxCheckPlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces })),
      [{ id: "flux-webhook-refresh", runModel: false, runTraces: true }]
    );

    const storageDay2CheckPlan = makeBranch("storage-day2-check-edit", () => {
      fs.appendFileSync(path.join(repo, "scripts/tla/checks/storage_day2.mjs"), "\n");
    });
    assert.equal(storageDay2CheckPlan.mode, "incremental");
    assert.deepEqual(
      storageDay2CheckPlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces })),
      [{ id: "storage-day2", runModel: false, runTraces: true }]
    );

    const newSuitePlan = makeBranch("new-suite", () => {
      writeFile(path.join(repo, "specs/tla/NewSpec.tla"), "---- MODULE NewSpec ----\n====\n");
      writeFile(path.join(repo, "specs/tla/NewSpec.cfg"), "SPECIFICATION Spec\n");
      const mPath = path.join(repo, "specs/tla/manifest.json");
      const m = JSON.parse(fs.readFileSync(mPath, "utf8"));
      m.suites.push({ id: "new-spec", tla: "NewSpec.tla", cfg: "NewSpec.cfg", traces: [] });
      writeFile(mPath, JSON.stringify(m, null, 2));
    });
    assert.equal(newSuitePlan.mode, "incremental");
    assert.deepEqual(
      newSuitePlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces })),
      [{ id: "new-spec", runModel: true, runTraces: true }]
    );

    const manifestTraceEditPlan = makeBranch("manifest-trace-edit", () => {
      const mPath = path.join(repo, "specs/tla/manifest.json");
      const m = JSON.parse(fs.readFileSync(mPath, "utf8"));
      const s = m.suites.find((x) => x.id === "bootstrap-dag");
      const traceRel = "traces/informer_01_same_gen_replacement_launcher_first.ndjson";
      s.traces = [traceRel];
      writeFile(mPath, JSON.stringify(m, null, 2));
    });
    assert.equal(manifestTraceEditPlan.mode, "incremental");
    assert.deepEqual(
      manifestTraceEditPlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces })),
      [{ id: "bootstrap-dag", runModel: false, runTraces: true }]
    );

    const baseManifest = loadAndValidateManifest(REPO_ROOT);
    const versionBumpPlan = makeBranch("version-bump", () => {
      const mPath = path.join(repo, "specs/tla/manifest.json");
      const m = JSON.parse(fs.readFileSync(mPath, "utf8"));
      m.everystateVersion = "0.4.7";
      writeFile(mPath, JSON.stringify(m, null, 2));
    });
    assert.equal(versionBumpPlan.mode, "full");
    assert.equal(versionBumpPlan.allowCache, undefined);
    assert.equal(versionBumpPlan.suites.every((s) => s.allowCache === false && s.runModel && s.runTraces), true);
    assert.notEqual(versionBumpPlan.suites[0].modelHash, baseManifest.suites[0].modelHash);

    const workflowPlan = makeBranch("workflow-edit", () => {
      fs.appendFileSync(path.join(repo, ".github/workflows/release.yml"), "\n");
    });
    assert.equal(workflowPlan.mode, "full");
    assert.equal(workflowPlan.suites.length, 16);
    assert.equal(workflowPlan.suites.every((s) => s.allowCache === false && s.saveCache === true), true);

    const runnerPlan = makeBranch("runner-edit", () => {
      fs.appendFileSync(path.join(repo, "scripts/tla/run-suite.mjs"), "\n");
    });
    assert.equal(runnerPlan.mode, "full");
    assert.equal(runnerPlan.suites.every((s) => s.allowCache === false), true);

    const testOnlyPlan = makeBranch("test-only", () => {
      fs.appendFileSync(path.join(repo, "scripts/tla/test.mjs"), "\n");
    });
    assert.equal(testOnlyPlan.mode, "incremental");
    assert.equal(testOnlyPlan.hasSuites, false);

    const extraTlaFilePlan = makeBranch("unrecognized-tla-dir-file", () => {
      writeFile(path.join(repo, "specs/tla/extra.json"), "{}\n");
    });
    assert.equal(extraTlaFilePlan.mode, "full");
    assert.equal(extraTlaFilePlan.suites.every((s) => s.allowCache === false), true);

    git(repo, "checkout", "main");
    const pushPlan = computePlan({ repoRoot: repo, eventName: "push", baseRef: "" });
    assert.equal(pushPlan.mode, "full");
    assert.equal(pushPlan.suites.every((s) => s.allowCache === false && s.saveCache === true), true);

    const dispatchPlan = computePlan({ repoRoot: repo, eventName: "workflow_dispatch", baseRef: "" });
    assert.equal(dispatchPlan.mode, "full");
    assert.equal(dispatchPlan.suites.every((s) => s.allowCache === false && s.saveCache === false), true);

    git(repo, "checkout", "-b", "helper-dep", "main");
    writeFile(path.join(repo, "specs/tla/SharedHelper.tla"), "---- MODULE SharedHelper ----\n====\n");
    const bootTlaPath = path.join(repo, "specs/tla/BootstrapDAG.tla");
    fs.writeFileSync(
      bootTlaPath,
      fs.readFileSync(bootTlaPath, "utf8").replace("EXTENDS Naturals", "EXTENDS Naturals, SharedHelper"),
      "utf8"
    );
    git(repo, "add", "-A");
    git(repo, "commit", "-m", "add shared helper");
    const manifestHelperDep = loadAndValidateManifest(repo);
    const hashBeforeHelperEdit = manifestHelperDep.suites.find((s) => s.id === "bootstrap-dag").modelHash;
    git(repo, "checkout", "-b", "helper-edit", "helper-dep");
    fs.appendFileSync(path.join(repo, "specs/tla/SharedHelper.tla"), "\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-m", "edit shared helper");
    const manifestHelperEdit = loadAndValidateManifest(repo);
    const hashAfterHelperEdit = manifestHelperEdit.suites.find((s) => s.id === "bootstrap-dag").modelHash;
    assert.notEqual(hashBeforeHelperEdit, hashAfterHelperEdit);
    const helperPlan = computePlan({ repoRoot: repo, eventName: "pull_request", baseRef: "helper-dep" });
    assert.equal(helperPlan.mode, "incremental");
    assert.deepEqual(
      helperPlan.suites.map((s) => s.id),
      ["bootstrap-dag"]
    );
    assertAllChangedModelHashesSelected(manifestHelperDep, manifestHelperEdit, helperPlan);

    git(repo, "checkout", "-b", "helper-delete", "helper-dep");
    fs.unlinkSync(path.join(repo, "specs/tla/SharedHelper.tla"));
    git(repo, "add", "-A");
    git(repo, "commit", "-m", "delete shared helper");
    const manifestHelperDelete = loadAndValidateManifest(repo);
    assert.notEqual(
      hashBeforeHelperEdit,
      manifestHelperDelete.suites.find((s) => s.id === "bootstrap-dag").modelHash
    );
    const helperDeletePlan = computePlan({ repoRoot: repo, eventName: "pull_request", baseRef: "helper-dep" });
    assert.equal(helperDeletePlan.mode, "incremental");
    assert.equal(helperDeletePlan.hasSuites, true);
    assert.deepEqual(
      helperDeletePlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces })),
      [{ id: "bootstrap-dag", runModel: true, runTraces: true }]
    );
    assertAllChangedModelHashesSelected(manifestHelperDep, manifestHelperDelete, helperDeletePlan);

    git(repo, "checkout", "-b", "transitive-instance-dep", "main");
    writeFile(path.join(repo, "specs/tla/LeafHelper.tla"), "---- MODULE LeafHelper ----\n====\n");
    writeFile(
      path.join(repo, "specs/tla/MidHelper.tla"),
      ["---- MODULE MidHelper ----", "INSTANCE LeafHelper", "===="].join("\n")
    );
    fs.writeFileSync(
      bootTlaPath,
      fs.readFileSync(bootTlaPath, "utf8").replace("EXTENDS Naturals", "EXTENDS Naturals\nLOCAL INSTANCE MidHelper"),
      "utf8"
    );
    git(repo, "add", "-A");
    git(repo, "commit", "-m", "add transitive instance helper");
    const manifestTransitiveDep = loadAndValidateManifest(repo);
    git(repo, "checkout", "-b", "transitive-instance-delete", "transitive-instance-dep");
    fs.unlinkSync(path.join(repo, "specs/tla/LeafHelper.tla"));
    git(repo, "add", "-A");
    git(repo, "commit", "-m", "delete transitive leaf helper");
    const manifestTransitiveDelete = loadAndValidateManifest(repo);
    assert.notEqual(
      manifestTransitiveDep.suites.find((s) => s.id === "bootstrap-dag").modelHash,
      manifestTransitiveDelete.suites.find((s) => s.id === "bootstrap-dag").modelHash
    );
    const transitiveDeletePlan = computePlan({
      repoRoot: repo,
      eventName: "pull_request",
      baseRef: "transitive-instance-dep",
    });
    assert.equal(transitiveDeletePlan.mode, "incremental");
    assert.equal(transitiveDeletePlan.hasSuites, true);
    assert.deepEqual(
      transitiveDeletePlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces })),
      [{ id: "bootstrap-dag", runModel: true, runTraces: true }]
    );
    assertAllChangedModelHashesSelected(manifestTransitiveDep, manifestTransitiveDelete, transitiveDeletePlan);

    git(repo, "checkout", "-b", "extra-file-base", "main");
    writeFile(path.join(repo, "specs/tla/extra.json"), "{}\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-m", "add extra json");
    git(repo, "checkout", "-b", "extra-file-delete", "extra-file-base");
    fs.unlinkSync(path.join(repo, "specs/tla/extra.json"));
    git(repo, "add", "-A");
    git(repo, "commit", "-m", "delete extra json");
    const extraDeletePlan = computePlan({ repoRoot: repo, eventName: "pull_request", baseRef: "extra-file-base" });
    assert.equal(extraDeletePlan.mode, "full");
    assert.equal(extraDeletePlan.suites.length, 16);
    assert.equal(extraDeletePlan.suites.every((s) => s.allowCache === false), true);

    git(repo, "checkout", "-b", "shared-cfg-base", "main");
    const bootSrc = fs.readFileSync(bootTlaPath, "utf8");
    writeFile(
      path.join(repo, "specs/tla/BootstrapDAGCopy.tla"),
      bootSrc.replace("MODULE BootstrapDAG", "MODULE BootstrapDAGCopy")
    );
    const mCfgPath = path.join(repo, "specs/tla/manifest.json");
    const mCfg = JSON.parse(fs.readFileSync(mCfgPath, "utf8"));
    mCfg.suites.push({
      id: "bootstrap-dag-copy",
      tla: "BootstrapDAGCopy.tla",
      cfg: "BootstrapDAG.cfg",
      traces: [],
    });
    writeFile(mCfgPath, JSON.stringify(mCfg, null, 2));
    git(repo, "add", "-A");
    git(repo, "commit", "-m", "add shared cfg suite");
    const manifestSharedCfgBase = loadAndValidateManifest(repo);
    git(repo, "checkout", "-b", "shared-cfg-edit", "shared-cfg-base");
    fs.appendFileSync(path.join(repo, "specs/tla/BootstrapDAG.cfg"), "\n");
    git(repo, "add", "-A");
    git(repo, "commit", "-m", "edit shared cfg");
    const manifestSharedCfgEdit = loadAndValidateManifest(repo);
    assert.notEqual(
      manifestSharedCfgBase.suites.find((s) => s.id === "bootstrap-dag").modelHash,
      manifestSharedCfgEdit.suites.find((s) => s.id === "bootstrap-dag").modelHash
    );
    assert.notEqual(
      manifestSharedCfgBase.suites.find((s) => s.id === "bootstrap-dag-copy").modelHash,
      manifestSharedCfgEdit.suites.find((s) => s.id === "bootstrap-dag-copy").modelHash
    );
    const sharedCfgPlan = computePlan({ repoRoot: repo, eventName: "pull_request", baseRef: "shared-cfg-base" });
    assert.equal(sharedCfgPlan.mode, "incremental");
    assert.equal(sharedCfgPlan.hasSuites, true);
    assert.deepEqual(
      sharedCfgPlan.suites.map((s) => ({ id: s.id, runModel: s.runModel, runTraces: s.runTraces })),
      [
        { id: "bootstrap-dag", runModel: true, runTraces: true },
        { id: "bootstrap-dag-copy", runModel: true, runTraces: true },
      ]
    );
    assertAllChangedModelHashesSelected(manifestSharedCfgBase, manifestSharedCfgEdit, sharedCfgPlan);
  });
}

function writeMockEverystate(binDir, logFile, { version = "0.4.6", failModel = false, failConform = false } = {}) {
  const scriptPath = path.join(binDir, "everystate");
  writeFile(
    scriptPath,
    [
      "#!/usr/bin/env python3",
      "import os, sys",
      `args = sys.argv[1:]`,
      `with open(${JSON.stringify(logFile)}, "a") as f:`,
      `    f.write(" ".join(args) + "\\n")`,
      `if args == ["--version"]:`,
      `    print("everystate ${version}")`,
      `    sys.exit(0)`,
      `if len(args) > 0 and args[0] == "conform":`,
      `    sys.exit(${failConform ? 20 : 0})`,
      `sys.exit(${failModel ? 12 : 0})`,
    ].join("\n") + "\n"
  );
  fs.chmodSync(scriptPath, 0o755);
}

function testRunSuiteAndCache() {
  withTempDir((tmp) => {
    const repo = path.join(tmp, "repo");
    copyTree(path.join(REPO_ROOT, "specs"), path.join(repo, "specs"));
    copyTree(path.join(REPO_ROOT, "scripts"), path.join(repo, "scripts"));

    const manifest = loadAndValidateManifest(repo);
    const suite = manifest.suites.find((s) => s.id === "upload-pack-budget");
    const cacheDir = path.join(tmp, "cache");
    const binDir = path.join(tmp, "bin");
    const logFile = path.join(tmp, "calls.log");
    const oldPath = process.env.PATH;

    try {
      process.env.PATH = `${binDir}:${oldPath}`;
      writeMockEverystate(binDir, logFile);

      const r1 = runSuite({
        repoRoot: repo,
        id: suite.id,
        runModel: true,
        runTraces: true,
        allowCache: true,
        expectedHash: suite.modelHash,
        cacheDir,
      });
      assert.equal(r1.modelExecuted, true);
      assert.equal(r1.cacheHit, false);
      assert.equal(r1.tracesExecuted, 5);
      const receiptPath = path.join(cacheDir, "receipt.json");
      assert.equal(verifyCacheReceipt(receiptPath, { everystateVersion: "0.4.6", ...suite }).valid, true);

      fs.writeFileSync(logFile, "", "utf8");
      const r2 = runSuite({
        repoRoot: repo,
        id: suite.id,
        runModel: true,
        runTraces: true,
        allowCache: true,
        expectedHash: suite.modelHash,
        cacheDir,
      });
      assert.equal(r2.modelExecuted, false);
      assert.equal(r2.cacheHit, true);
      assert.equal(r2.tracesExecuted, 5);
      const hitLog = fs.readFileSync(logFile, "utf8").trim().split("\n");
      assert.equal(hitLog.filter((l) => l.startsWith("-workers")).length, 0);
      assert.equal(hitLog.filter((l) => l.startsWith("conform ")).length, 5);

      const tampered = JSON.parse(fs.readFileSync(receiptPath, "utf8"));
      tampered.modelHash = "deadbeef";
      fs.writeFileSync(receiptPath, JSON.stringify(tampered), "utf8");
      const r3 = runSuite({
        repoRoot: repo,
        id: suite.id,
        runModel: true,
        runTraces: false,
        allowCache: true,
        expectedHash: suite.modelHash,
        cacheDir,
      });
      assert.equal(r3.modelExecuted, true);
      assert.equal(r3.cacheHit, false);

      const r4 = runSuite({
        repoRoot: repo,
        id: suite.id,
        runModel: true,
        runTraces: false,
        allowCache: false,
        expectedHash: suite.modelHash,
        cacheDir,
      });
      assert.equal(r4.modelExecuted, true);
      assert.equal(r4.cacheHit, false);

      fs.writeFileSync(logFile, "", "utf8");
      const r5 = runSuite({
        repoRoot: repo,
        id: suite.id,
        runModel: false,
        runTraces: true,
        allowCache: true,
        expectedHash: suite.modelHash,
        cacheDir,
      });
      assert.equal(r5.modelExecuted, false);
      assert.equal(r5.tracesExecuted, 5);
      const traceOnlyLog = fs.readFileSync(logFile, "utf8").trim().split("\n");
      assert.equal(traceOnlyLog.filter((l) => l.startsWith("-workers")).length, 0);
      assert.equal(traceOnlyLog.filter((l) => l.startsWith("conform ")).length, 5);

      assert.throws(
        () =>
          runSuite({
            repoRoot: repo,
            id: suite.id,
            runModel: true,
            runTraces: true,
            allowCache: false,
            expectedHash: "wrong",
            cacheDir,
          }),
        /Model hash mismatch/
      );

      writeMockEverystate(binDir, logFile, { version: "0.4.5" });
      assert.throws(
        () =>
          runSuite({
            repoRoot: repo,
            id: suite.id,
            runModel: true,
            runTraces: false,
            allowCache: false,
            expectedHash: suite.modelHash,
            cacheDir,
          }),
        /Unexpected everystate version/
      );

      writeMockEverystate(binDir, logFile, { failModel: true });
      const failCacheDir = path.join(tmp, "fail-cache");
      assert.throws(
        () =>
          runSuite({
            repoRoot: repo,
            id: suite.id,
            runModel: true,
            runTraces: false,
            allowCache: false,
            expectedHash: suite.modelHash,
            cacheDir: failCacheDir,
          }),
        /model check failed/
      );
      assert.equal(fs.existsSync(path.join(failCacheDir, "receipt.json")), false);

      writeMockEverystate(binDir, logFile, { failConform: true });
      assert.throws(
        () =>
          runSuite({
            repoRoot: repo,
            id: suite.id,
            runModel: false,
            runTraces: true,
            allowCache: false,
            expectedHash: suite.modelHash,
            cacheDir: failCacheDir,
          }),
        /conform failed/
      );
    } finally {
      process.env.PATH = oldPath;
    }
  });
}

function testTraceChecksAndMutations() {
  const realTraces = path.join(REPO_ROOT, "specs/tla/traces");
  runUploadPackChecks(realTraces);
  runTlsBootChecks(realTraces);
  runFluxChecks(realTraces);
  runStorageDay2Checks(realTraces);

  withTempDir((tmp) => {
    copyTree(realTraces, path.join(tmp, "traces"));
    const swappedTraces = path.join(tmp, "traces");
    fs.copyFileSync(
      path.join(swappedTraces, "tlsboot_04_crash_after_tlscrt_and_recover_ip_change.ndjson"),
      path.join(swappedTraces, "tlsboot_03_crash_after_cacrt_and_recover_ip_change.ndjson")
    );
    assert.throws(() => runTlsBootChecks(swappedTraces), /missing step/);

    const up3Path = path.join(swappedTraces, "uploadpack_03_concurrent_cancel_inflight_frees_slot_and_budget.ndjson");
    const lines = fs
      .readFileSync(up3Path, "utf8")
      .trim()
      .split(/\r?\n/)
      .map((l) => JSON.parse(l));
    const mutated = lines.map((entry) => {
      if (entry.state?.phase?.r2 === "Reserving") {
        entry.state.phase.r2 = "HoldingSlot";
      }
      return JSON.stringify(entry);
    });
    fs.writeFileSync(up3Path, mutated.join("\n") + "\n", "utf8");
    assert.throws(() => runUploadPackChecks(swappedTraces), /missing step/);

    const fluxLeakTraces = path.join(tmp, "flux-leak-traces");
    copyTree(realTraces, fluxLeakTraces);
    const flux04Path = path.join(fluxLeakTraces, "flux_04_dual_path_failure_redacted.ndjson");
    const flux04Lines = fs
      .readFileSync(flux04Path, "utf8")
      .trim()
      .split(/\r?\n/)
      .map((l) => JSON.parse(l));
    const mutatedFlux04 = flux04Lines.map((entry) => {
      if (entry.state?.lastSecErr?.c1 === "webhook_transport_redacted") {
        entry.state.lastSecErr.c1 = "raw_url_h1";
      }
      return JSON.stringify(entry);
    });
    fs.writeFileSync(flux04Path, mutatedFlux04.join("\n") + "\n", "utf8");
    assert.throws(() => runFluxChecks(fluxLeakTraces), /secret token leaked/);

    const fluxSwapTraces = path.join(tmp, "flux-swap-traces");
    copyTree(realTraces, fluxSwapTraces);
    fs.copyFileSync(
      path.join(fluxSwapTraces, "flux_02_path_rotation_404_single_retry.ndjson"),
      path.join(fluxSwapTraces, "flux_01_late_response_reordering.ndjson")
    );
    assert.throws(() => runFluxChecks(fluxSwapTraces), /missing step|forbidden/);

    const storageSelTraces = path.join(tmp, "storage-sel-traces");
    copyTree(realTraces, storageSelTraces);
    const s5Path = path.join(storageSelTraces, "storage_05_same_slot_same_size_swap_blocks_wipe.ndjson");
    const s5Lines = fs
      .readFileSync(s5Path, "utf8")
      .trim()
      .split(/\r?\n/)
      .map((l) => JSON.parse(l));
    const mutatedS5 = s5Lines.map((entry, idx) => {
      if (idx === 1 && entry.state?.gitDiskSelector) {
        entry.state.gitDiskSelector.id_d1 = "SlotByPath";
      }
      return JSON.stringify(entry);
    });
    fs.writeFileSync(s5Path, mutatedS5.join("\n") + "\n", "utf8");
    assert.throws(() => runStorageDay2Checks(storageSelTraces), /SlotByPath selector/);

    const storageFenceTraces = path.join(tmp, "storage-fence-traces");
    copyTree(realTraces, storageFenceTraces);
    const s4Path = path.join(storageFenceTraces, "storage_04_drain_pending_pvc_race_abort_and_tombstone.ndjson");
    const s4Lines = fs
      .readFileSync(s4Path, "utf8")
      .trim()
      .split(/\r?\n/)
      .map((l) => JSON.parse(l));
    s4Lines[s4Lines.length - 1].state.admissionFenceActive["nfs-nas"] = false;
    fs.writeFileSync(s4Path, s4Lines.map((e) => JSON.stringify(e)).join("\n") + "\n", "utf8");
    assert.throws(() => runStorageDay2Checks(storageFenceTraces), /tombstoned pool nfs-nas/);

    const storageSwapTraces = path.join(tmp, "storage-swap-traces");
    copyTree(realTraces, storageSwapTraces);
    fs.copyFileSync(
      path.join(storageSwapTraces, "storage_05_same_slot_same_size_swap_blocks_wipe.ndjson"),
      path.join(storageSwapTraces, "storage_04_drain_pending_pvc_race_abort_and_tombstone.ndjson")
    );
    assert.throws(() => runStorageDay2Checks(storageSwapTraces), /missing step|invariant violated/);
  });
}

function testWorkflowVerificationGate() {
  const workflowPath = path.join(REPO_ROOT, ".github/workflows/release.yml");
  const workflow = fs.readFileSync(workflowPath, "utf8");
  assert.equal(workflow.includes("if: ${{ always() }}"), true);
  assert.equal(workflow.includes("PLAN_RESULT: ${{ needs.plan.result }}"), true);
  assert.equal(workflow.includes("VERIFY_RESULT: ${{ needs.verify-tla.result }}"), true);
  assert.equal(workflow.includes("HAS_SUITES: ${{ needs.plan.outputs.has_suites }}"), true);
  assert.equal(
    workflow.includes("if: success() && (startsWith(github.ref, 'refs/tags/v') || github.event_name == 'workflow_dispatch')"),
    true
  );

  const marker = "- name: Enforce verification gate";
  const markerIdx = workflow.indexOf(marker);
  assert.ok(markerIdx >= 0, "Enforce verification gate step missing");
  const afterMarker = workflow.slice(markerIdx);
  const runIdx = afterMarker.indexOf("run: |\n");
  assert.ok(runIdx >= 0, "Enforce verification gate run block missing");
  const afterRun = afterMarker.slice(runIdx + "run: |\n".length);
  const lines = [];
  for (const line of afterRun.split(/\r?\n/)) {
    if (line.trim() === "") {
      break;
    }
    assert.ok(line.startsWith("          "), `Unexpected indentation in gate script: ${line}`);
    lines.push(line.slice("          ".length));
  }
  const gateScript = lines.join("\n") + "\n";

  const cases = [
    { plan: "success", verify: "success", hasSuites: "true", want: 0 },
    { plan: "success", verify: "skipped", hasSuites: "false", want: 0 },
    { plan: "success", verify: "failure", hasSuites: "true", want: 1 },
    { plan: "success", verify: "cancelled", hasSuites: "true", want: 1 },
    { plan: "success", verify: "skipped", hasSuites: "true", want: 1 },
    { plan: "success", verify: "success", hasSuites: "false", want: 1 },
    { plan: "failure", verify: "skipped", hasSuites: "", want: 1 },
    { plan: "failure", verify: "skipped", hasSuites: "false", want: 1 },
    { plan: "cancelled", verify: "skipped", hasSuites: "false", want: 1 },
  ];

  for (const tc of cases) {
    const res = spawnSync("bash", ["-euo", "pipefail", "-c", gateScript], {
      env: {
        ...process.env,
        PLAN_RESULT: tc.plan,
        VERIFY_RESULT: tc.verify,
        HAS_SUITES: tc.hasSuites,
        MODE: "incremental",
        REASON: "test",
      },
      encoding: "utf8",
    });
    assert.equal(
      res.status,
      tc.want,
      `Gate mismatch for plan=${tc.plan} verify=${tc.verify} hasSuites=${tc.hasSuites}: got ${res.status}, stderr=${res.stderr}`
    );
  }
}

testRealManifest();
testCompletenessNegativeFixtures();
testTlaCommentAndDependencyParsing();
testGitIncrementalPlanning();
testRunSuiteAndCache();
testTraceChecksAndMutations();
testWorkflowVerificationGate();
console.log("ALL_TLA_CI_PLANNER_TESTS_OK");
