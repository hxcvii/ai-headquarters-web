import { readFileSync, existsSync } from "node:fs";
import { join, resolve } from "node:path";
import { spawnSync } from "node:child_process";

const root = process.cwd();
const htmlFiles = ["index.html", "claude-design.html", "personal.html", "app.html", "hq-office.html", "hq-visual.html", "office.html"];
const failures = [];
const checks = [];

function pass(label) { checks.push(label); }
function fail(label, detail = "") { failures.push({ label, detail }); }

for (const file of htmlFiles) {
  const fullPath = resolve(root, file);
  if (!existsSync(fullPath)) {
    fail("Required page exists", file);
    continue;
  }

  const source = readFileSync(fullPath, "utf8");
  pass(file + " exists");

  const scripts = [...source.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi)];
  let inlineIndex = 0;
  for (const match of scripts) {
    const attrs = match[1] || "";
    const code = match[2] || "";
    if (/\bsrc\s*=/.test(attrs) || /\btype\s*=\s*["'](?:application\/json|importmap)["']/.test(attrs)) continue;
    if (!code.trim()) continue;

    inlineIndex += 1;
    const isModule = /\btype\s*=\s*["']module["']/.test(attrs);
    const args = isModule ? ["--check", "--input-type=module"] : ["--check"];
    const result = spawnSync(process.execPath, args, { input: code, encoding: "utf8" });
    if (result.status !== 0) {
      fail(file + " inline script " + inlineIndex + " syntax", (result.stderr || result.stdout || "Node syntax check failed").trim());
    } else {
      pass(file + " inline script " + inlineIndex + " syntax");
    }
  }

  const markup = source
    .replace(/<script\b[\s\S]*?<\/script\s*>/gi, "")
    .replace(/<style\b[\s\S]*?<\/style\s*>/gi, "");
  const ids = [...markup.matchAll(/\bid\s*=\s*["']([^"']+)["']/gi)].map(m => m[1]);
  const duplicates = ids.filter((id, i) => ids.indexOf(id) !== i);
  if (duplicates.length) fail(file + " unique static IDs", [...new Set(duplicates)].join(", "));
  else pass(file + " unique static IDs");

  for (const match of markup.matchAll(/\bhref\s*=\s*["']\.\/([^"'?#]+)["']/gi)) {
    const target = match[1];
    if (!existsSync(join(root, target))) fail(file + " local link target", target);
  }
}

const index = readFileSync(resolve(root, "index.html"), "utf8");
if (index.includes('url=./claude-design.html') && index.includes('href="./claude-design.html"')) pass("Main entry routes to the approved Claude visual experience");
else fail("Main entry route", "Expected ./claude-design.html as the default destination");
if (index.includes('href="./hq-office.html"') && index.includes('href="./app.html"')) pass("Legacy 3D and operations pages remain reachable");
else fail("Legacy routes", "Expected links to ./hq-office.html and ./app.html");

const visualHome = readFileSync(resolve(root, "claude-design.html"), "utf8");
if (visualHome.split('src="./hq-office.html?embed=1"').length - 1 === 2 && !visualHome.includes("ai-headquarters-preview.pages.dev")) pass("Approved visual home embeds the local 3D headquarters in both views");
else fail("Visual home 3D integration", "Expected two local hq-office.html embeds and no remote preview dependency");
if (visualHome.includes('href="./personal.html"')) pass("Full personal workspace remains reachable from the visual home");
else fail("Workspace route", "Expected a route from the approved visual home to personal.html");

const personal = readFileSync(resolve(root, "personal.html"), "utf8");
const backup = readFileSync(resolve(root, "src/domain/backup.js"), "utf8");
const intelligence = readFileSync(resolve(root, "src/domain/project-intelligence.js"), "utf8");
if (personal.includes('from "./src/domain/personal-workspace.js"') && existsSync(resolve(root, "src/domain/personal-workspace.js"))) pass("Personal command center uses the tested workspace domain");
else fail("Personal workspace domain", "Expected personal.html to import src/domain/personal-workspace.js");
for (const feature of ["allNotes", "allActivity", "generateReport", "hq-personal-workspace", "exportBackup", "importBackup", "backupFile", "hq-personal-recovery-before-import", "projectDetail", "detailSummary", "detailPriorities", "detailTasks", "detailNotes", "detailReports", "detailActivity", "homeInsights", "projectInsights", "data-open-project"]) {
  if (personal.includes(feature)) pass("Personal workspace feature: " + feature);
  else fail("Personal workspace feature", feature);
}
if (/supabase|createClient\s*\(|fetch\s*\(/i.test(personal)) fail("Personal workspace stays local-only", "Unexpected backend or network integration found");
else pass("Personal workspace stays local-only");
if (backup.includes("validateBackupText") && backup.includes("MAX_BYTES") && backup.includes("schemaVersion")) pass("Versioned backup validation and size limits exist");
else fail("Backup validation", "Expected schema validation and a bounded file size");
if (personal.includes('from "./src/domain/project-intelligence.js"') && intelligence.includes("getWorkspaceIntelligence") && intelligence.includes("buildDailyPriorities")) pass("Project detail UI uses the local intelligence engine");
else fail("Project intelligence integration", "Expected project intelligence module and UI integration");
if (existsSync(resolve(root, "tests/project-intelligence.test.mjs"))) pass("Project intelligence regression tests exist");
else fail("Project intelligence tests", "Expected tests/project-intelligence.test.mjs");

const office = readFileSync(resolve(root, "hq-office.html"), "utf8");
if (existsSync(resolve(root, "src/data/demo-organization.js")) && office.includes("./src/data/demo-organization.js")) pass("3D demo data is isolated in a dedicated provider module");
else fail("Demo data isolation", "Expected hq-office.html to import src/data/demo-organization.js");
if (/new\s+THREE\.WebGLRenderer/.test(office) && /id=["']scene["']/.test(office)) {
  pass("3D headquarters uses a real WebGL renderer");
} else {
  fail("3D headquarters renderer", "Expected #scene and THREE.WebGLRenderer");
}
if (/DEMO|داده‌های نمایشی|نمایشی/.test(office)) pass("3D sample content is visibly identified");
else fail("3D sample-data disclosure", "A visible DEMO/sample-data disclosure is required");
if (/supabase|createClient\s*\(/i.test(office)) fail("3D demo remains backend-isolated", "Unexpected Supabase/client integration found");
else pass("3D demo remains backend-isolated");

const app = readFileSync(resolve(root, "app.html"), "utf8");
if (existsSync(resolve(root, "src/domain/workflow.js")) && app.includes("./src/domain/workflow.js")) pass("Operational console imports the shared domain state machine");
else fail("Shared domain state machine", "Expected app.html to import src/domain/workflow.js");
if (office.includes('href="./app.html"') && app.includes('href="./hq-office.html"')) pass("3D headquarters and operations console have reciprocal navigation");
else fail("Cross-navigation", "Expected reciprocal links between hq-office.html and app.html");
if (/const\s+WORKFLOW_WRITES_ENABLED\s*=\s*false\s*;/.test(app) && /async\s+function\s+requireManager\s*\(/.test(app)) {
  pass("Operational write gate remains disabled by default");
} else {
  fail("Operational write gate", "Expected WORKFLOW_WRITES_ENABLED=false and requireManager()");
}
if ((app.match(/\.eq\(['"]organization_id['"],\s*ORG\)/g) || []).length >= 5) {
  pass("Operational list queries include organization scope");
} else {
  fail("Operational organization scope", "Expected organization_id filters in core list queries");
}

console.log("AI Headquarters validation: " + checks.length + " passed, " + failures.length + " failed");
for (const item of checks) console.log("PASS  " + item);
for (const item of failures) console.error("FAIL  " + item.label + (item.detail ? " — " + item.detail : ""));

if (failures.length) process.exitCode = 1;
