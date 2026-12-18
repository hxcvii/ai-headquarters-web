const nowISO = (value) => value || new Date().toISOString();
const id = (prefix, now) => prefix + "_" + Date.parse(now) + "_" + Math.random().toString(36).slice(2, 8);
const clamp = (value, min, max) => Math.min(max, Math.max(min, Number(value) || 0));
const copy = (value) => structuredClone(value);

export function createWorkspace(seed = {}) {
  return {
    version: 1,
    projects: copy(seed.projects || []),
    tasks: copy(seed.tasks || []),
    notes: copy(seed.notes || []),
    reports: copy(seed.reports || []),
    activity: copy(seed.activity || [])
  };
}

export function recordActivity(workspace, event, now = new Date().toISOString()) {
  const next = copy(workspace);
  next.activity.unshift({
    id: id("evt", now), type: event.type || "update",
    entityType: event.entityType || "workspace", entityId: event.entityId || null,
    message: String(event.message || "یک تغییر ثبت شد").slice(0, 240), createdAt: now
  });
  next.activity = next.activity.slice(0, 500);
  return next;
}

export function addProject(workspace, input, now = new Date().toISOString()) {
  const next = copy(workspace);
  const project = {
    id: input.id || id("prj", now), name: String(input.name || "").trim(),
    description: String(input.description || "").trim(), status: input.status || "active",
    progress: clamp(input.progress, 0, 100), owner: String(input.owner || "تعیین نشده"),
    due: input.due || "", createdAt: now, updatedAt: now
  };
  if (!project.name) throw new Error("نام پروژه الزامی است");
  next.projects.unshift(project);
  return recordActivity(next, { type: "created", entityType: "project", entityId: project.id, message: "پروژه «" + project.name + "» ایجاد شد" }, now);
}

export function updateProject(workspace, projectId, patch, now = new Date().toISOString()) {
  const next = copy(workspace);
  const project = next.projects.find(item => item.id === projectId);
  if (!project) throw new Error("پروژه پیدا نشد");
  const allowed = ["name", "description", "status", "progress", "owner", "due"];
  for (const key of allowed) if (Object.hasOwn(patch, key)) project[key] = key === "progress" ? clamp(patch[key], 0, 100) : String(patch[key]);
  if (!project.name.trim()) throw new Error("نام پروژه نمی‌تواند خالی باشد");
  project.updatedAt = now;
  return recordActivity(next, { type: "updated", entityType: "project", entityId: project.id, message: "پروژه «" + project.name + "» به‌روزرسانی شد" }, now);
}

export function addTask(workspace, input, now = new Date().toISOString()) {
  const next = copy(workspace);
  const project = input.projectId ? next.projects.find(item => item.id === input.projectId) : null;
  if (input.projectId && !project) throw new Error("پروژه مرتبط پیدا نشد");
  const task = {
    id: input.id || id("tsk", now), title: String(input.title || "").trim(),
    projectId: project?.id || null, projectName: project?.name || "بدون پروژه",
    owner: String(input.owner || "تعیین نشده"), priority: input.priority || "normal",
    status: input.status || "open", due: input.due || "", createdAt: now, updatedAt: now
  };
  if (!task.title) throw new Error("عنوان کار الزامی است");
  next.tasks.unshift(task);
  return recordActivity(next, { type: "created", entityType: "task", entityId: task.id, message: "کار «" + task.title + "» ثبت شد" }, now);
}

export function updateTask(workspace, taskId, patch, now = new Date().toISOString()) {
  const next = copy(workspace);
  const task = next.tasks.find(item => item.id === taskId);
  if (!task) throw new Error("کار پیدا نشد");
  for (const key of ["title", "owner", "priority", "status", "due"]) {
    if (Object.hasOwn(patch, key)) task[key] = String(patch[key]);
  }
  if (Object.hasOwn(patch, "projectId")) {
    const project = patch.projectId ? next.projects.find(item => item.id === patch.projectId) : null;
    if (patch.projectId && !project) throw new Error("پروژه مرتبط پیدا نشد");
    task.projectId = project?.id || null;
    task.projectName = project?.name || "بدون پروژه";
  }
  if (!task.title.trim()) throw new Error("عنوان کار نمی‌تواند خالی باشد");
  task.updatedAt = now;
  return recordActivity(next, { type: "status", entityType: "task", entityId: task.id, message: "وضعیت کار «" + task.title + "» تغییر کرد" }, now);
}

export function addNote(workspace, input, now = new Date().toISOString()) {
  const next = copy(workspace);
  const project = input.projectId ? next.projects.find(item => item.id === input.projectId) : null;
  if (input.projectId && !project) throw new Error("پروژه مرتبط پیدا نشد");
  const note = {
    id: input.id || id("nte", now), title: String(input.title || "").trim(),
    body: String(input.body || "").trim(), projectId: project?.id || null,
    projectName: project?.name || "یادداشت عمومی", createdAt: now, updatedAt: now
  };
  if (!note.title || !note.body) throw new Error("عنوان و متن یادداشت الزامی است");
  next.notes.unshift(note);
  return recordActivity(next, { type: "created", entityType: "note", entityId: note.id, message: "یادداشت «" + note.title + "» ذخیره شد" }, now);
}

export function addReport(workspace, input, now = new Date().toISOString()) {
  const next = copy(workspace);
  const report = {
    id: input.id || id("rpt", now), title: String(input.title || "").trim(),
    body: String(input.body || "").trim(), source: input.source || "گزارش دستی",
    projectId: input.projectId || null,
    projectName: input.projectId ? (next.projects.find(item => item.id === input.projectId)?.name || "پروژه نامشخص") : "گزارش عمومی",
    createdAt: now
  };
  if (input.projectId && !next.projects.some(item => item.id === input.projectId)) throw new Error("پروژه مرتبط پیدا نشد");
  if (!report.title || !report.body) throw new Error("عنوان و متن گزارش الزامی است");
  next.reports.unshift(report);
  return recordActivity(next, { type: "created", entityType: "report", entityId: report.id, message: "گزارش «" + report.title + "» ثبت شد" }, now);
}

export function deriveSummary(workspace) {
  const projects = workspace.projects || [];
  const tasks = workspace.tasks || [];
  const openTasks = tasks.filter(task => task.status !== "done" && task.status !== "cancelled");
  const completedTasks = tasks.filter(task => task.status === "done");
  const activeProjects = projects.filter(project => project.status === "active");
  const averageProgress = projects.length
    ? Math.round(projects.reduce((sum, project) => sum + clamp(project.progress, 0, 100), 0) / projects.length)
    : 0;
  return {
    projectCount: projects.length, activeProjects: activeProjects.length,
    taskCount: tasks.length, openTasks: openTasks.length,
    completedTasks: completedTasks.length, noteCount: (workspace.notes || []).length,
    averageProgress, recentActivity: (workspace.activity || []).slice(0, 8)
  };
}

export function createDailyBrief(workspace, now = new Date().toISOString()) {
  const summary = deriveSummary(workspace);
  const stalled = (workspace.projects || []).filter(project => project.status === "on_hold");
  const overdue = (workspace.tasks || []).filter(task => task.due && task.status !== "done" && Date.parse(task.due) < Date.parse(now));
  const title = "گزارش وضعیت ستاد";
  const body = [
    "پروژه‌ها: " + summary.projectCount + " مورد، " + summary.activeProjects + " مورد فعال.",
    "وظایف: " + summary.openTasks + " باز و " + summary.completedTasks + " تکمیل‌شده.",
    "میانگین پیشرفت پروژه‌ها: " + summary.averageProgress + "٪.",
    "پروژه‌های متوقف: " + stalled.length + " مورد.",
    "کارهای دارای موعد گذشته: " + overdue.length + " مورد."
  ].join("\n");
  return addReport(workspace, { title, body, source: "جمع‌بندی محلی خودکار" }, now);
}

export function serializeWorkspace(workspace) {
  return JSON.stringify(createWorkspace(workspace));
}

export function parseWorkspace(raw, fallback = {}) {
  if (!raw) return createWorkspace(fallback);
  try {
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object" || parsed.version !== 1) return createWorkspace(fallback);
    return createWorkspace(parsed);
  } catch {
    return createWorkspace(fallback);
  }
}
