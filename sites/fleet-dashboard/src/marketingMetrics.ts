export type Group = {
  kind: string;
  key: string;
  name?: string;
  events: Record<string, number>;
  spend: number | null;
  revenue: number | null;
  giftRevenue: number | null;
  clicks: number;
  impressions: number;
  missing: boolean;
  users: number;
  payers: number;
  active: number;
  eligible: number;
  payback: number | null;
  retention: Record<string, [number, number]>;
  ltv: Record<string, [number, number]>;
};
export type Report = {
  lab?: boolean;
  sandbox?: boolean;
  groups: Group[];
  latest: string | null;
  configured: boolean;
  options: Record<string, string[]>;
};
export function ratio(a: number | null, b: number | null) {
  return a === null || !b ? null : a / b;
}
export function event(g: Group, key: string) {
  return g.events[key] ?? 0;
}
export function period(days: number, now = Date.now(), offset = 1) {
  const date = (n: number) =>
    new Date(now + 10800000 - 86400000 * n).toISOString().slice(0, 10);
  return { start: date(offset + days - 1), end: date(offset) };
}
export function previous(start: string, end: string) {
  const span = Date.parse(end) - Date.parse(start) + 86400000;
  const shift = (d: string) =>
    new Date(Date.parse(d) - span).toISOString().slice(0, 10);
  return { start: shift(start), end: shift(end) };
}
export function csv(rows: string[][]) {
  return (
    "\ufeff" +
    rows
      .map((row) =>
        row
          .map(
            (cell) =>
              '"' +
              (/^[\s]*[=+@-]/.test(cell) ? "'" : "") +
              cell.replaceAll('"', '""') +
              '"',
          )
          .join(";"),
      )
      .join("\r\n")
  );
}
export function rates(g: Group) {
  return {
    cpc: ratio(g.spend, g.clicks),
    cpi: ratio(g.spend, event(g, "install")),
    cpa: ratio(g.spend, event(g, "connected")),
    cac: ratio(g.spend, event(g, "purchase")),
    roas: ratio(g.revenue, g.spend),
    arpu: ratio(g.revenue, g.users),
    arppu: ratio(g.revenue, g.payers),
  };
}
