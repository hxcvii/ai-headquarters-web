import test from "node:test";
import assert from "node:assert/strict";
import { createWorkspace, addProject, addTask, updateTask } from "../src/domain/personal-workspace.js";
import { analyzeTask, analyzeProjects, buildDailyPriorities, getWorkspaceIntelligence } from "../src/domain/project-intelligence.js";

const now = "2026-12-18T10:00:00.000Z";
function fixture() {
  let state = addProject(createWorkspace(), { name: "Alpha", due: "2026-12-19" }, now);
  const id = state.projects[0].id;
  state = addTask(state, { title: "Blocked", projectId: id, status: "blocked", priority: "high" }, now);
  state = addTask(state, { title: "Overdue urgent", projectId: id, due: "2026-12-17", priority: "urgent" }, now);
  state = addTask(state, { title: "Done", projectId: id, status: "done" }, now);
  return state;
}

test("task analysis scores blockers, overdue work and due-soon work deterministically", () => {
  const blocked = analyzeTask({ title: "B", status: "blocked", priority: "high" }, now);
  assert.equal(blocked.score, 75);
  assert.ok(blocked.signals.includes("مسدود شده"));
  const overdue = analyzeTask({ title: "O", status: "open", priority: "urgent", due: "2026-12-17" }, now);
  assert.equal(overdue.score, 70);
  assert.equal(overdue.overdue, true);
  const soon = analyzeTask({ title: "S", status: "open", priority: "normal", due: "2026-12-19" }, now);
  assert.equal(soon.dueSoon, true);
  assert.equal(soon.score, 25);
});

test("non-ISO or localized dates are not falsely classified as overdue", () => {
  const result = analyzeTask({ title: "Legacy", status: "open", due: "۱۴۰۵/۱۰/۱۰" }, now);
  assert.equal(result.overdue, false);
  assert.equal(result.dueSoon, false);
});

test("project risk summarizes task pressure and produces an actionable recommendation", () => {
  const state = fixture();
  const result = analyzeProjects(state, now)[0];
  assert.equal(result.taskCount, 3);
  assert.equal(result.openCount, 2);
  assert.equal(result.blockedCount, 1);
  assert.equal(result.overdueCount, 1);
  assert.equal(result.level, "critical");
  assert.match(result.recommendation, /مانع/);
});

test("daily priorities exclude completed and cancelled tasks and rank urgent work", () => {
  const state = fixture();
  const priorities = buildDailyPriorities(state, now);
  assert.equal(priorities.length, 2);
  assert.equal(priorities[0].title, "Blocked");
});

test("workspace intelligence returns project and task-level indicators", () => {
  const result = getWorkspaceIntelligence(fixture(), now);
  assert.equal(result.criticalProjects, 1);
  assert.equal(result.blockedTasks, 1);
  assert.equal(result.overdueTasks, 1);
});

test("completed and paused projects do not accrue risk scores", () => {
  let state = fixture();
  state = updateTask(state, state.tasks[0].id, { status: "done" }, now);
  const project = state.projects[0];
  const changed = { ...state, projects: state.projects.map(p => ({ ...p, status: "on_hold" })) };
  assert.equal(analyzeProjects(changed, now)[0].score, 0);
});
