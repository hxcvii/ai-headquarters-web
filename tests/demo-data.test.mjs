import test from "node:test";
import assert from "node:assert/strict";
import {
  departments,
  employees,
  missionSamples,
  statusColors
} from "../src/data/demo-organization.js";

test("demo organization contains eight uniquely identified departments", () => {
  assert.equal(departments.length, 8);
  assert.equal(new Set(departments.map(d => d.id)).size, departments.length);
  assert.ok(departments.every(d => d.name && d.en && d.room));
});

test("demo employees are fictional sample records assigned to known departments", () => {
  assert.equal(employees.length, 12);
  assert.equal(new Set(employees.map(e => e.id)).size, employees.length);
  const departmentIds = new Set(departments.map(d => d.id));
  assert.ok(employees.every(e => departmentIds.has(e.dept)));
  assert.ok(employees.every(e => e.name && e.title && e.status));
});

test("demo missions reference known departments and bounded progress values", () => {
  const departmentIds = new Set(departments.map(d => d.id));
  for (const [departmentId, missions] of Object.entries(missionSamples)) {
    assert.ok(departmentIds.has(departmentId));
    assert.ok(Array.isArray(missions));
    for (const [title, progress] of missions) {
      assert.equal(typeof title, "string");
      assert.ok(progress >= 0 && progress <= 100);
    }
  }
});

test("demo employee statuses have display colors", () => {
  for (const employee of employees) assert.ok(statusColors[employee.status]);
});
