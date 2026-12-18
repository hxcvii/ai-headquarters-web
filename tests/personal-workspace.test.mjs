import test from "node:test";
import assert from "node:assert/strict";
import {
  createWorkspace, addProject, updateProject, addTask, updateTask,
  addNote, addReport, deriveSummary, createDailyBrief, parseWorkspace, serializeWorkspace
} from "../src/domain/personal-workspace.js";

const time = "2026-12-18T10:00:00.000Z";

test("project creation records a linked activity event and validates required name", () => {
  const state = addProject(createWorkspace(), { name: "HQ", progress: 130 }, time);
  assert.equal(state.projects[0].name, "HQ");
  assert.equal(state.projects[0].progress, 100);
  assert.match(state.activity[0].message, /HQ/);
  assert.throws(() => addProject(createWorkspace(), { name: " " }, time), /نام پروژه/);
});

test("project updates clamp progress and preserve immutable input", () => {
  const initial = addProject(createWorkspace(), { name: "HQ" }, time);
  const changed = updateProject(initial, initial.projects[0].id, { progress: -8, status: "on_hold" }, time);
  assert.equal(initial.projects[0].progress, 0);
  assert.equal(changed.projects[0].progress, 0);
  assert.equal(changed.projects[0].status, "on_hold");
  assert.equal(changed.activity.length, 2);
});

test("tasks require valid linked projects and follow their project identity", () => {
  const withProject = addProject(createWorkspace(), { name: "HQ" }, time);
  const projectId = withProject.projects[0].id;
  const withTask = addTask(withProject, { title: "Test", projectId }, time);
  assert.equal(withTask.tasks[0].projectId, projectId);
  assert.equal(withTask.tasks[0].projectName, "HQ");
  const done = updateTask(withTask, withTask.tasks[0].id, { status: "done" }, time);
  assert.equal(done.tasks[0].status, "done");
  assert.throws(() => addTask(withProject, { title: "Bad", projectId: "missing" }, time), /پروژه مرتبط/);
});

test("notes and reports are persisted as first-class workspace records", () => {
  const base = addProject(createWorkspace(), { name: "HQ" }, time);
  const noted = addNote(base, { title: "تصمیم", body: "حفظ طراحی فعلی", projectId: base.projects[0].id }, time);
  const reported = addReport(noted, { title: "گزارش", body: "پیشرفت مناسب" }, time);
  assert.equal(reported.notes.length, 1);
  assert.equal(reported.reports.length, 1);
  assert.equal(reported.activity.length, 3);
});

test("dashboard summary and daily brief derive from actual workspace records", () => {
  let state = addProject(createWorkspace(), { name: "A", progress: 60 }, time);
  state = addTask(state, { title: "One", projectId: state.projects[0].id }, time);
  state = updateTask(state, state.tasks[0].id, { status: "done" }, time);
  const summary = deriveSummary(state);
  assert.equal(summary.projectCount, 1);
  assert.equal(summary.completedTasks, 1);
  assert.equal(summary.averageProgress, 60);
  const brief = createDailyBrief(state, time);
  assert.match(brief.reports[0].body, /وظایف/);
});

test("workspace serialization is versioned and malformed data falls back safely", () => {
  const state = addProject(createWorkspace(), { name: "Persist" }, time);
  assert.equal(parseWorkspace(serializeWorkspace(state)).projects[0].name, "Persist");
  assert.equal(parseWorkspace("{bad").projects.length, 0);
  assert.equal(parseWorkspace(JSON.stringify({ version: 99 })).version, 1);
});

test("reports can be associated with an existing project", () => {
  const base = addProject(createWorkspace(), { name: "HQ" }, time);
  const projectId = base.projects[0].id;
  const reported = addReport(base, { title: "Sprint", body: "Ready", projectId }, time);
  assert.equal(reported.reports[0].projectId, projectId);
  assert.equal(reported.reports[0].projectName, "HQ");
  assert.throws(() => addReport(base, { title: "Bad", body: "No project", projectId: "missing" }, time), /پروژه مرتبط/);
});
