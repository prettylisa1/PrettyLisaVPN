export interface Package {
  unit?: "month" | "year" | "week" | "day";
  label?: string;
  recurring?: boolean;
  months: number;
  RUB: number;
  USD: number;
  recommended: boolean;
}
export interface Promo {
  code: string;
  percent: number;
  fixed: number;
  currency: "RUB" | "USD" | null;
  months: number[];
  priority?: number;
  limit: number | null;
  per_account: number | null;
  first_payments?: number | null;
  first_only: boolean;
  automatic: boolean;
}
export interface Arm {
  name: string;
  weight: number;
  packages: Package[];
  promos: Promo[];
  confirm_payment: boolean;
  routes: string[];
  stack?: boolean;
}
export interface Draft {
  kind?: "experiment" | "tariff" | "promo";
  preview_live?: boolean;
  testers?: Record<string, number>;
  assignments?: Record<string, number>;
  priority?: number;
  traffic?: number;
  replaces?: string | null;
  registered_from?: string | null;
  registered_until?: string | null;
  expired_days?: number | null;
  platforms?: string[];
  languages?: string[];
  plans?: string[];
  sources?: string[];
  exclude?: string[];
  name: string;
  starts: string;
  ends: string;
  audience: "first" | "repeat" | "all";
  countries: string[];
  emails?: string[] | null;
  variants: Arm[];
}
export interface Metric {
  variant: number;
  day: string;
  monthly?: number;
  seen: number;
  started: number;
  buyers: number;
  payments: number;
  grants?: number;
  revenue: number;
  discount: number;
  uses: number;
}
export interface Experiment {
  id: string;
  document: Draft;
  published: string | null;
  stopped: string | null;
  codes: {
    code: string;
    variant: number;
    pending: number;
    paid: number;
    revenue: number;
  }[];
  stats: Metric[];
  days: Metric[];
}
export const sections = {
  experiment: "A/B-тесты",
  tariff: "Тарифы",
  promo: "Промокоды",
  archive: "Архив",
} as const;
export type Section = keyof typeof sections;

export function kindOf(d: Draft) {
  if (d.kind === "promo") return "promo";
  return d.variants.length > 1 ? "experiment" : "tariff";
}

export function sectionOf(item: Experiment, now = Date.now()): Section {
  if (
    item.stopped ||
    (item.published &&
      item.document.ends &&
      Date.parse(item.document.ends) <= now)
  )
    return "archive";
  return kindOf(item.document);
}

export function sectionFromHash(hash: string): Section {
  const name = hash.slice(1);
  return Object.hasOwn(sections, name) ? (name as Section) : "experiment";
}

export function campaignLabel(d: Draft) {
  return { experiment: "A/B-тест", tariff: "Тариф", promo: "Промокод" }[
    kindOf(d)
  ];
}

// JSONB key order is not part of the commercial terms. Keep array order and
// every pricing, route and checkout field, including future backend fields.
function ordered(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(ordered);
  if (value && typeof value === "object")
    return Object.fromEntries(
      Object.entries(value)
        .sort(([a], [b]) => a.localeCompare(b))
        .map(([k, v]) => [k, ordered(v)]),
    );
  return value;
}

function terms({ name, weight, ...rest }: Arm) {
  return JSON.stringify(ordered(rest));
}

export function outcome(test: Experiment, all: Experiment[], now = Date.now()) {
  if (
    !test.published ||
    kindOf(test.document) !== "experiment" ||
    sectionOf(test, now) !== "archive"
  )
    return null;
  const next = all.filter(
    (i) => i.published && i.document.replaces === test.id,
  );
  const tariff =
    next.length === 1 && kindOf(next[0].document) === "tariff" ? next[0] : null;
  const matches = tariff
    ? test.document.variants.filter(
        (arm) => terms(arm) === terms(tariff.document.variants[0]),
      )
    : [];
  const active =
    tariff &&
    all.filter(
      (i) =>
        i.published &&
        !i.stopped &&
        status(i, now) === "Идёт" &&
        kindOf(i.document) === "tariff" &&
        terms(i.document.variants[0]) === terms(tariff.document.variants[0]),
    );
  return {
    active: active?.length === 1 ? active[0] : null,
    tariff,
    choice: matches.length === 1 ? matches[0].name : null,
    summary: test.stats.some((s) => s.payments > 0)
      ? "Победитель автоматически не определяется"
      : "В отчёте нет оплат. Победитель не определён",
  };
}

export function status(item: Experiment, now = Date.now()) {
  if (item.stopped) return item.published ? "Остановлен" : "Черновик закрыт";
  if (!item.published)
    return item.document.preview_live ? "Предпроверка" : "Черновик";
  if (item.document.ends && Date.parse(item.document.ends) <= now)
    return "Завершён";
  return Date.parse(item.document.starts) > now ? "Запланирован" : "Идёт";
}
export const rub = (minor: number) =>
  new Intl.NumberFormat("ru", { style: "currency", currency: "RUB" }).format(
    minor / 100,
  );
export function metrics(m?: Metric) {
  const rate = m?.seen ? m.buyers / m.seen : null;
  const margin =
    rate !== null && m
      ? (1.96 *
          Math.sqrt(
            (rate * (1 - rate)) / m.seen + 3.8416 / (4 * m.seen ** 2),
          )) /
        (1 + 3.8416 / m.seen)
      : 0;
  const center =
    rate !== null && m
      ? (rate + 3.8416 / (2 * m.seen)) / (1 + 3.8416 / m.seen)
      : 0;
  const pct = (n: number) => (n * 100).toFixed(2) + "%";
  return {
    rate: rate === null ? "—" : pct(rate),
    range:
      rate === null
        ? "—"
        : pct(Math.max(0, center - margin)) +
          " – " +
          pct(Math.min(1, center + margin)),
    average: m?.payments ? rub(m.revenue / m.payments) : "—",
    perUser: m?.seen ? rub(m.revenue / m.seen) : "—",
  };
}
export function parseEmails(text: string): string[] {
  return [
    ...new Set(
      text
        .split(/[,;\n]+/)
        .map((s) => s.trim().toLowerCase())
        .filter(Boolean),
    ),
  ];
}

export function emailError(emails: Draft["emails"]): string {
  if (emails == null) return "";
  if (!emails.length) return "Укажите хотя бы один email.";

  if (emails.some((s) => !/^[^\s@<>]+@[^\s@<>.]+(?:\.[^\s@<>.]+)+$/.test(s)))
    return "Проверьте адреса и разделите их запятыми или переносами строк.";
  return "";
}

export function emailScope(emails: Draft["emails"]): string {
  return emails == null
    ? "Без ограничения по email"
    : "Только указанные email (" + emails.length + ")";
}

export function newArm(name: string): Arm {
  return {
    name,
    weight: 100,
    packages: [{ months: 1, RUB: 0, USD: 0, recommended: false }],
    promos: [],
    routes: ["SBP"],
    confirm_payment: false,
  };
}

export function payload(d: Draft) {
  return {
    ...d,
    preview_live: false,
    ends: d.ends || null,
    variants: d.variants.map((v) => ({
      ...v,
      packages:
        d.kind === "promo"
          ? []
          : v.packages.map((p) => ({
              ...p,
              RUB: p.RUB || null,
              USD: p.USD || null,
            })),
    })),
  };
}
export function assign(
  d: Draft,
  key: "testers" | "assignments",
  index: number,
  addresses: string[],
) {
  const map = d[key] ?? {};
  for (const a of Object.keys(map)) if (map[a] === index) delete map[a];
  for (const a of addresses) map[a] = index;
  d[key] = map;
}
export function term(p: Package) {
  return (
    p.months +
    " " +
    { day: "дн.", week: "нед.", month: "мес.", year: "г." }[p.unit ?? "month"] +
    (p.label ? " · " + p.label : "") +
    (p.recurring ? " · автопродление" : "")
  );
}
