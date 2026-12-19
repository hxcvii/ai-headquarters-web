import test from "node:test";
import assert from "node:assert/strict";
import { createWorkspace, addProject, addTask, addNote } from "../src/domain/personal-workspace.js";
import { createBackupEnvelope, serializeBackup, validateBackupText } from "../src/domain/backup.js";
const time = "2026-12-18T10:00:00.000Z";
function sample() {
  let state = addProject(createWorkspace(), { name: "HQ", progress: 35 }, time);
  state = addTask(state, { title: "Test", projectId: state.projects[0].id }, time);
  return addNote(state, { title: "Decision", body: "Keep current UI", projectId: state.projects[0].id }, time);
}
test("backup round-trips workspace records and metadata", () => {
  const state = sample(), result = validateBackupText(serializeBackup(state, time));
  assert.equal(result.ok, true);
  assert.deepEqual(result.workspace, state);
  assert.equal(result.counts.projects, 1);
  assert.equal(result.exportedAt, time);
});
test("backup envelope has stable format and schema version", () => {
  const envelope = createBackupEnvelope(sample(), time);
  assert.equal(envelope.format, "ai-headquarters-personal-backup");
  assert.equal(envelope.schemaVersion, 1);
  assert.equal(envelope.workspace.version, 1);
});
test("rejects malformed, unsupported, oversized, and unrelated files", () => {
  assert.equal(validateBackupText("{").ok, false);
  assert.equal(validateBackupText(JSON.stringify({ format: "other", schemaVersion: 1 })).ok, false);
  assert.equal(validateBackupText(JSON.stringify({ format: "ai-headquarters-personal-backup", schemaVersion: 9 })).ok, false);
  assert.equal(validateBackupText("x".repeat(10 * 1024 * 1024 + 1)).ok, false);
});
test("rejects duplicate IDs and dangling task project references", () => {
  const duplicate = createBackupEnvelope(sample(), time);
  duplicate.workspace.projects.push({ ...duplicate.workspace.projects[0] });
  assert.match(validateBackupText(JSON.stringify(duplicate)).error, /شناسه/);
  const dangling = createBackupEnvelope(sample(), time);
  dangling.workspace.tasks[0].projectId = "missing";
  assert.match(validateBackupText(JSON.stringify(dangling)).error, /پروژه‌ای ناموجود/);
});
test("rejects invalid project progress and note links", () => {
  const badProgress = createBackupEnvelope(sample(), time);
  badProgress.workspace.projects[0].progress = 150;
  assert.equal(validateBackupText(JSON.stringify(badProgress)).ok, false);
  const badNote = createBackupEnvelope(sample(), time);
  badNote.workspace.notes[0].projectId = "missing";
  assert.equal(validateBackupText(JSON.stringify(badNote)).ok, false);
});
