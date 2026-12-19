import test from "node:test";
import assert from "node:assert/strict";
import {
  projectNext,
  missionNext,
  ideaNext,
  getAllowedTransitions,
  canTransition
} from "../src/domain/workflow.js";

test("project lifecycle only exposes supported transitions", () => {
  assert.deepEqual(projectNext.backlog, ["active", "on_hold", "archived"]);
  assert.equal(canTransition("project", "backlog", "active"), true);
  assert.equal(canTransition("project", "active", "completed"), true);
  assert.equal(canTransition("project", "completed", "active"), false);
  assert.equal(canTransition("project", "archived", "active"), false);
});

test("mission assignment and review lifecycle are explicit", () => {
  assert.deepEqual(missionNext.ready, ["blocked", "cancelled"]);
  assert.equal(canTransition("mission", "assigned", "blocked"), true);
  assert.equal(canTransition("mission", "review", "accepted"), true);
  assert.equal(canTransition("mission", "accepted", "closed"), true);
  assert.equal(canTransition("mission", "running", "closed"), false);
});

test("idea evaluation lifecycle cannot revive terminal states", () => {
  assert.deepEqual(ideaNext.inbox, ["researching", "scored", "rejected", "parked"]);
  assert.equal(canTransition("idea", "scored", "approved"), true);
  assert.equal(canTransition("idea", "approved", "parked"), true);
  assert.equal(canTransition("idea", "rejected", "inbox"), false);
  assert.equal(canTransition("idea", "converted", "approved"), false);
});

test("unknown entities and states fail closed", () => {
  assert.deepEqual(getAllowedTransitions("agent", "planned"), []);
  assert.deepEqual(getAllowedTransitions("mission", "unknown"), []);
  assert.equal(canTransition("unknown", "draft", "ready"), false);
});

test("transition definitions are immutable", () => {
  assert.equal(Object.isFrozen(projectNext), true);
  assert.equal(Object.isFrozen(projectNext.backlog), true);
  assert.throws(() => projectNext.backlog.push("invalid"));
});
