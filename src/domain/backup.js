const MAX_BYTES = 10 * 1024 * 1024;
const MAX_RECORDS = 10000;
const COLLECTIONS = ["projects", "tasks", "notes", "reports", "activity"];
const isObject = value => value !== null && typeof value === "object" && !Array.isArray(value);
const boundedString = (value, max = 5000) => typeof value === "string" && value.length <= max;

export function createBackupEnvelope(workspace, exportedAt = new Date().toISOString()) {
  const snapshot = { version: 1 };
  for (const key of COLLECTIONS) snapshot[key] = structuredClone(workspace[key] || []);
  return { format: "ai-headquarters-personal-backup", schemaVersion: 1, exportedAt, app: "AI Headquarters", workspace: snapshot };
}

export function validateBackupText(raw) {
  if (typeof raw !== "string" || !raw.trim()) return { ok: false, error: "فایل پشتیبان خالی است." };
  if (new TextEncoder().encode(raw).byteLength > MAX_BYTES) return { ok: false, error: "حجم فایل بیشتر از ۱۰ مگابایت است." };
  let data;
  try { data = JSON.parse(raw); } catch { return { ok: false, error: "ساختار JSON فایل معتبر نیست." }; }
  if (!isObject(data) || data.format !== "ai-headquarters-personal-backup" || data.schemaVersion !== 1) return { ok: false, error: "این فایل پشتیبان معتبر یا نسخه آن پشتیبانی‌شده نیست." };
  if (!isObject(data.workspace) || data.workspace.version !== 1) return { ok: false, error: "نسخه ساختار فضای کاری پشتیبانی نمی‌شود." };

  const workspace = { version: 1 };
  let total = 0;
  for (const key of COLLECTIONS) {
    const list = data.workspace[key] ?? [];
    if (!Array.isArray(list)) return { ok: false, error: "ساختار بخش «" + key + "» معتبر نیست." };
    total += list.length;
    if (total > MAX_RECORDS) return { ok: false, error: "تعداد رکوردهای فایل از حد مجاز بیشتر است." };
    if (!list.every(isObject)) return { ok: false, error: "یکی از رکوردهای «" + key + "» معتبر نیست." };
    const ids = list.map(item => item.id);
    if (ids.some(value => typeof value !== "string" && typeof value !== "number") || new Set(ids.map(String)).size !== ids.length) return { ok: false, error: "شناسه‌های بخش «" + key + "» نامعتبر یا تکراری هستند." };
    workspace[key] = structuredClone(list);
  }
  const projectIds = new Set(workspace.projects.map(item => String(item.id)));
  for (const project of workspace.projects) {
    if (!boundedString(project.name, 300) || !Number.isFinite(Number(project.progress)) || Number(project.progress) < 0 || Number(project.progress) > 100) return { ok: false, error: "اطلاعات یکی از پروژه‌ها معتبر نیست." };
  }
  for (const task of workspace.tasks) {
    if (!boundedString(task.title, 500) || !boundedString(task.status, 40)) return { ok: false, error: "اطلاعات یکی از وظایف معتبر نیست." };
    if (task.projectId != null && !projectIds.has(String(task.projectId))) return { ok: false, error: "یکی از وظایف به پروژه‌ای ناموجود متصل است." };
  }
  for (const note of workspace.notes) {
    if (!boundedString(note.title, 500) || !boundedString(note.body, 10000)) return { ok: false, error: "ساختار یکی از یادداشت‌ها معتبر نیست." };
    if (note.projectId != null && !projectIds.has(String(note.projectId))) return { ok: false, error: "یکی از یادداشت‌ها به پروژه‌ای ناموجود متصل است." };
  }
  for (const report of workspace.reports) {
    if (!boundedString(report.title, 500) || !boundedString(report.body, 10000)) return { ok: false, error: "ساختار یکی از گزارش‌ها معتبر نیست." };
  }
  return { ok: true, workspace, exportedAt: boundedString(data.exportedAt, 80) ? data.exportedAt : null, counts: Object.fromEntries(COLLECTIONS.map(key => [key, workspace[key].length])) };
}

export function serializeBackup(workspace, exportedAt) {
  return JSON.stringify(createBackupEnvelope(workspace, exportedAt), null, 2);
}
