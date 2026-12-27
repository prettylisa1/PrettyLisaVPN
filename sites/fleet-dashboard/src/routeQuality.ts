export const periods = {
  "1h": "Час",
  "24h": "Сутки",
  "7d": "7 дней",
  "30d": "30 дней",
};
export type Period = keyof typeof periods;
type Route = { method: string; relay: string; exit: string };
export type Row = Route & {
  platform: string;
  mode: string;
  mean: number | null;
  p95: number | null;
  success: number;
  failed: number;
  errors: Record<string, number>;
};
export type Quality = {
  periods: Record<
    Period,
    { rows: Row[]; omitted: number; trend: [number, number][] }
  >;
  quarantine: (Route & { until: string; reason: string })[];
  checks: (Route & { at: string; status: string; code: string })[];
};
export function percent(ok: number, failed: number) {
  return ok + failed
    ? ((100 * ok) / (ok + failed)).toLocaleString("ru-RU", {
        maximumFractionDigits: 1,
      }) + "%"
    : "—";
}
export function matrix(rows: Row[]) {
  const exits = Array.from(new Set(rows.map((row) => row.exit))).sort();
  const relays = Array.from(new Set(rows.map((row) => row.relay))).sort();
  const cells = new Map<string, { ok: number; failed: number }>();
  for (const row of rows) {
    const key = row.relay + "/" + row.exit;
    const cell = cells.get(key) ?? { ok: 0, failed: 0 };
    cell.ok += row.success;
    cell.failed += row.failed;
    cells.set(key, cell);
  }
  return { exits, relays, cells };
}
