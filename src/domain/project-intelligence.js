const OPEN = new Set(["open", "in_progress", "blocked"]);
const PRIORITY = { urgent: 40, high: 25, normal: 10, low: 5 };

function dateOnly(value) {
  if (typeof value !== "string" || !/^\\d{4}-\\d{2}-\\d{2}$/.test(value)) return null;
  const time = Date.parse(value + "T00:00:00.000Z");
  return Number.isFinite(time) ? time : null;
}

function dayStart(now) {
  const d = new Date(now);
  return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate());
}

export function analyzeTask(task, now = new Date().toISOString()) {
  if (!OPEN.has(task.status || "open")) return { ...task, score: 0, overdue: false, dueSoon: false, signals: [] };
  const today = dayStart(now);
  const due = dateOnly(task.due);
  const overdue = due !== null && due < today;
  const dueSoon = due !== null && due >= today && due <= today + 2 * 86400000;
  const signals = [];
  let score = PRIORITY[task.priority] || PRIORITY.normal;
  if (task.status === "blocked") { score += 50; signals.push("مسدود شده"); }
  if (overdue) { score += 30; signals.push("موعد گذشته"); }
  if (dueSoon) { score += 15; signals.push("موعد نزدیک"); }
  if (task.priority === "urgent") signals.push("اولویت فوری");
  else if (task.priority === "high") signals.push("اولویت بالا");
  return { ...task, score, overdue, dueSoon, signals };
}

export function analyzeProjects(workspace, now = new Date().toISOString()) {
  const today = dayStart(now);
  return (workspace.projects || []).map(project => {
    const related = (workspace.tasks || []).filter(task => String(task.projectId) === String(project.id));
    const open = related.filter(task => OPEN.has(task.status || "open"));
    const analyzed = open.map(task => analyzeTask(task, now));
    const blocked = analyzed.filter(task => task.status === "blocked").length;
    const overdue = analyzed.filter(task => task.overdue).length;
    const urgent = analyzed.filter(task => task.priority === "urgent").length;
    const high = analyzed.filter(task => task.priority === "high").length;
    const due = dateOnly(project.due);
    const projectDueSoon = due !== null && due >= today && due <= today + 3 * 86400000;
    let score = blocked * 25 + overdue * 18 + urgent * 12 + high * 6 + Math.max(0, open.length - 5) * 3;
    if (projectDueSoon && project.status === "active") score += 8;
    if (project.status === "on_hold" || project.status === "completed") score = 0;
    const level = score >= 45 ? "critical" : score >= 20 ? "watch" : "stable";
    const reasons = [];
    if (blocked) reasons.push(blocked + " کار مسدود");
    if (overdue) reasons.push(overdue + " کار با موعد گذشته");
    if (urgent) reasons.push(urgent + " کار فوری");
    if (open.length > 5) reasons.push("حجم کار باز بالا");
    if (projectDueSoon && project.status === "active") reasons.push("موعد پروژه نزدیک است");
    const recommendation = blocked
      ? "ابتدا مانع کارهای مسدود را برطرف کن."
      : overdue
        ? "کارهای عقب‌افتاده را بازبینی و موعدشان را تعیین تکلیف کن."
        : urgent
          ? "کار فوری این پروژه را در برنامه امروز قرار بده."
          : open.length > 5
            ? "پروژه را به چند خروجی کوچک‌تر تقسیم کن."
            : projectDueSoon
              ? "پیش از موعد، وضعیت تحویل پروژه را بررسی کن."
              : "برنامه فعلی را ادامه بده و پیشرفت را ثبت کن.";
    return { project, taskCount: related.length, openCount: open.length, completedCount: related.filter(task => task.status === "done").length, blockedCount: blocked, overdueCount: overdue, urgentCount: urgent, score, level, reasons, recommendation, prioritizedTasks: analyzed.sort((a,b) => b.score-a.score) };
  }).sort((a,b) => b.score-a.score || String(a.project.name).localeCompare(String(b.project.name), "fa"));
}

export function buildDailyPriorities(workspace, now = new Date().toISOString(), limit = 5) {
  return (workspace.tasks || [])
    .map(task => analyzeTask(task, now))
    .filter(task => OPEN.has(task.status || "open"))
    .sort((a,b) => b.score-a.score || (dateOnly(a.due) ?? Infinity) - (dateOnly(b.due) ?? Infinity))
    .slice(0, Math.max(0, limit));
}

export function getWorkspaceIntelligence(workspace, now = new Date().toISOString()) {
  const projects = analyzeProjects(workspace, now);
  const priorities = buildDailyPriorities(workspace, now);
  return {
    projects,
    priorities,
    criticalProjects: projects.filter(item => item.level === "critical").length,
    watchProjects: projects.filter(item => item.level === "watch").length,
    blockedTasks: (workspace.tasks || []).filter(task => task.status === "blocked").length,
    overdueTasks: (workspace.tasks || []).filter(task => analyzeTask(task, now).overdue).length
  };
}
