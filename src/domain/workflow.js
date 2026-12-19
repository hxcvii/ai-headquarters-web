const freezeTransitions = (definition) => Object.freeze(
  Object.fromEntries(
    Object.entries(definition).map(([state, next]) => [state, Object.freeze([...next])])
  )
);

export const projectNext = freezeTransitions({
  backlog: ["active", "on_hold", "archived"],
  active: ["on_hold", "waiting_approval", "completed"],
  on_hold: ["active", "archived"],
  waiting_approval: ["active", "on_hold", "completed"],
  completed: ["archived"],
  archived: []
});

export const missionNext = freezeTransitions({
  draft: ["ready", "cancelled"],
  ready: ["blocked", "cancelled"],
  assigned: ["ready", "blocked", "cancelled"],
  blocked: ["ready", "cancelled"],
  review: ["accepted", "changes_requested"],
  changes_requested: ["ready", "cancelled"],
  accepted: ["closed"],
  closed: [],
  running: [],
  failed: [],
  cancelled: []
});

export const ideaNext = freezeTransitions({
  inbox: ["researching", "scored", "rejected", "parked"],
  researching: ["scored", "rejected", "parked"],
  scored: ["approved", "rejected", "parked"],
  approved: ["rejected", "parked"],
  rejected: [],
  parked: [],
  converted: []
});

export const workflowTransitions = Object.freeze({
  project: projectNext,
  mission: missionNext,
  idea: ideaNext
});

export function getAllowedTransitions(entity, currentState) {
  return workflowTransitions[entity]?.[currentState] ?? Object.freeze([]);
}

export function canTransition(entity, currentState, nextState) {
  return getAllowedTransitions(entity, currentState).includes(nextState);
}
