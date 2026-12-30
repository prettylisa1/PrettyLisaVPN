import { useEffect, useState } from "react";
import ReportNavigation from "./ReportNavigation";
import MarketingImport from "./MarketingImport";
import {
  csv,
  event,
  period,
  previous,
  rates,
  ratio,
  type Report,
  type Group,
} from "./marketingMetrics";
import { outlines } from "./marketingMap";
import "./marketing.css";

const sections = [
  "Обзор",
  "Кампании",
  "Воронка",
  "География",
  "Платформы",
  "Удержание",
  "Доходы",
  "Сертификаты",
  "Источники и качество",
];
const filters: Record<string, string> = {
  source: "Источник",
  campaign: "ID кампании",
  country: "Страна",
  platform: "Платформа",
  lang: "Язык",
  version: "Версия",
  plan: "Тариф",
};
const steps: Record<string, string> = {
  visit: "Визиты",
  download: "Нажатия «Скачать»",
  file_request: "Запросы APK",
  install: "Первые запуски",
  demo: "DEMO",
  registration: "Регистрации",
  connected: "Первое VPN-подключение",
  reconnected: "Повторные подключения",
  checkout: "Начало оплаты",
  purchase: "Первые оплаты",
  renewal: "Продления",
};
const gifts: Record<string, string> = {
  gift_view: "Страница подарков",
  gift_term: "Выбор срока",
  gift_checkout: "Оформление",
  gift: "Оплачено",
  delivered: "Доставлено",
  redeemed: "Активировано",
  recipient_paid: "Получатель затем оплатил подписку",
};
const n = (v: number | null, d = 0) =>
  v === null ? "—" : v.toLocaleString("ru-RU", { maximumFractionDigits: d });
const pc = (v: number | null) => (v === null ? "—" : n(100 * v, 1) + "%");
function table(head: string[], rows: string[][]) {
  function save() {
    const a = document.createElement("a");
    a.href = URL.createObjectURL(
      new Blob([csv([head, ...rows])], { type: "text/csv;charset=utf-8" }),
    );
    a.download = "PrettyLisaVPN-marketing.csv";
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  }
  return (
    <>
      <div className="mk-scroll">
        <table>
          <thead>
            <tr>
              {head.map((h) => (
                <th key={h}>{h}</th>
              ))}
            </tr>
          </thead>
          <tbody>
            {rows.map((r, j) => (
              <tr key={j}>
                {r.map((v, i) => (
                  <td key={i}>{v}</td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {rows.length ? (
        <button onClick={save}>Скачать CSV</button>
      ) : (
        <p>За выбранный период нет данных.</p>
      )}
    </>
  );
}
function Chart({ days }: { days: Group[] }) {
  const [key, set] = useState("spend");
  const values = days.map((g) => ({
    date: g.key,
    value:
      key === "spend" ? g.spend : key === "revenue" ? g.revenue : event(g, key),
  }));
  const max = Math.max(...values.map((x) => x.value ?? 0), 0.01);
  return (
    <div>
      <select
        aria-label="Показатель графика"
        value={key}
        onChange={(e) => set(e.target.value)}
      >
        {Object.entries({ spend: "Расходы", revenue: "Доходы", ...steps }).map(
          ([k, v]) => (
            <option value={k} key={k}>
              {v}
            </option>
          ),
        )}
      </select>
      <div className="mk-bars">
        {values.map(({ date, value }) => (
          <div key={date}>
            <svg
              width="100%"
              height="135"
              viewBox="0 0 20 130"
              preserveAspectRatio="none"
              role="img"
              aria-label={date + " · " + n(value, 4)}
            >
              <title>
                {date} · {n(value, 4)}
              </title>
              <rect
                x="1"
                width="18"
                rx="1"
                y={130 - (126 * (value ?? 0)) / max}
                height={(126 * (value ?? 0)) / max}
                fill="#7346bb"
              />
            </svg>
            {values.length <= 15 && <small>{date.slice(8)}</small>}
          </div>
        ))}
      </div>
      <small>
        Дни с данными · максимум {n(max, 4)} · наведите на столбец для
        детализации
      </small>
    </div>
  );
}
function Content({
  r,
  prior,
  tab,
  focus,
}: {
  r: Report;
  prior: Report;
  tab: number;
  focus: (s: string, c: string) => void;
}) {
  const group = (kind: string) =>
    r.groups
      .filter((x) => x.kind === kind)
      .sort((a, b) =>
        kind === "day"
          ? a.key.localeCompare(b.key)
          : event(b, "visit") - event(a, "visit"),
      );
  const all = group("overview")[0],
    old = prior.groups.find((x) => x.kind === "overview")!;
  const campaigns = group("campaign"),
    days = group("day"),
    sources = group("source");
  const flow = (labels: Record<string, string>) => {
    let last = 0;
    return table(
      ["Событие", "Количество", "К предыдущей строке", "Стоимость события"],
      Object.entries(labels).map(([key, label]) => {
        const v = event(all, key),
          rate = pc(ratio(v, last));
        last = v;
        return [label, n(v), rate, n(ratio(all.spend, v), 4)];
      }),
    );
  };
  const summary = (list: Group[]) =>
    table(
      [
        "Срез",
        "Расход",
        "Показы",
        "Клики",
        "Визиты",
        "Запуски",
        "DEMO",
        "Регистрации",
        "VPN",
        "Оплаты",
        "Выручка",
        "CAC",
        "ROAS",
      ],
      list.map((g) => [
        g.name ? g.name + " · " + g.key : g.key,
        n(g.spend, 4),
        n(g.impressions),
        n(g.clicks),
        ...[
          "visit",
          "install",
          "demo",
          "registration",
          "connected",
          "purchase",
        ].map((k) => n(event(g, k))),
        n(g.revenue, 2),
        n(rates(g).cac, 2),
        pc(rates(g).roas),
      ]),
    );
  const cards: [string, (g: Group) => number | null][] = [
    ["Расход", (g) => g.spend],
    ["Клики", (g) => g.clicks],
    ["Первые запуски", (g) => event(g, "install")],
    ["Регистрации", (g) => event(g, "registration")],
    ["Первое VPN", (g) => event(g, "connected")],
    ["Первые оплаты", (g) => event(g, "purchase")],
    ["Доход", (g) => g.revenue],
    ["CAC", (g) => rates(g).cac],
  ];
  const unknown = sources.find((x) => x.key === "unknown");
  const known = (key: string) =>
    pc(
      ratio(
        event(all, key) - (unknown ? event(unknown, key) : 0),
        event(all, key),
      ),
    );
  const visits = new Map(
    group("country").map((g) => [g.key, event(g, "visit")]),
  );
  const highest = Math.max(1, ...visits.values());
  const cohort = (g: Group, k: string) => {
    const v = g.retention[k];
    return v ? pc(ratio(...v)) + " · " + v.join("/") : "—";
  };
  return (
    <>
      {all.missing && (
        <p role="alert">
          Отсутствует курс на дату операции. Итоговые денежные метрики скрыты.
        </p>
      )}
      {tab === 0 && (
        <>
          <div className="mk-cards">
            {cards.map(([label, get]) => {
              const v = get(all),
                before = get(old);
              return (
                <article key={label}>
                  {label}
                  <strong>{n(v, 2)}</strong>
                  <small>
                    Ранее {n(before, 2)} ·{" "}
                    {pc(v !== null && before ? (v - before) / before : null)}
                  </small>
                </article>
              );
            })}
          </div>
          <section>
            <h2>Динамика по дням</h2>
            {days.length ? <Chart days={days} /> : <p>Данных пока нет</p>}
          </section>
          <section>
            <h2>Источники</h2>
            <p>
              Определён источник для {known("install")} первых запусков и{" "}
              {known("purchase")} первых оплат.
            </p>
            {summary(sources)}
          </section>
        </>
      )}
      {tab === 1 && (
        <section>
          <h2>Кампании</h2>
          <p>Выберите кампанию для всех разделов отчёта.</p>
          {campaigns.map((g) => (
            <button
              key={g.key}
              onClick={() => {
                const [s, c] = g.key.split(" / ");
                focus(s, c);
              }}
            >
              {g.name || g.key}
            </button>
          ))}
          {summary(campaigns)}
        </section>
      )}
      {tab === 2 && (
        <section>
          <h2>Действия пользователей</h2>
          <p>
            Отношения объёмов, а не доли уникальных людей. DEMO и регистрация
            необязательны. Один пользователь может подключаться много раз.
          </p>
          {flow(steps)}
          <h3>Сценарии первого запуска</h3>
          <p>
            DEMO / запуски ·{" "}
            {pc(ratio(event(all, "demo"), event(all, "install")))}　Регистрации
            / запуски ·{" "}
            {pc(ratio(event(all, "registration"), event(all, "install")))}
          </p>
        </section>
      )}
      {tab === 3 && (
        <section>
          <h2>Страны привлечения</h2>
          <p>
            По месту перехода или первого запуска. ZZ — страна неизвестна.
            Расходы без разбивки по странам не распределяются.
          </p>
          <svg
            viewBox="0 0 1440 600"
            width="100%"
            role="img"
            aria-label="Визиты по странам. Более насыщенный цвет означает больше визитов."
          >
            {outlines.map(([code, path]) => {
              const value = visits.get(code) || 0;
              return (
                <path
                  key={code}
                  d={path}
                  fill={value ? "#6523ae" : "#e4e4ed"}
                  fillOpacity={
                    value ? 0.25 + 0.75 * Math.sqrt(value / highest) : 1
                  }
                  stroke="#fff"
                  strokeWidth="1"
                  fillRule="evenodd"
                >
                  <title>
                    {code} · {value}
                  </title>
                </path>
              );
            })}
          </svg>
          <small>
            Визиты по странам · насыщенность от 1 до {highest} · Natural Earth
          </small>
          <div className="mk-grid">
            {group("country").map((g) => (
              <article key={g.key}>
                <strong>{g.key}</strong>
                {n(event(g, "visit"))} визитов
                <progress
                  max={Math.max(event(all, "visit"), 1)}
                  value={event(g, "visit")}
                />
              </article>
            ))}
          </div>
          {summary(group("country"))}
        </section>
      )}
      {tab === 4 && (
        <section>
          <h2>Платформы</h2>
          {summary(group("platform"))}
          <h2>Версии</h2>
          {summary(group("version"))}
          <h2>Языки</h2>
          {summary(group("lang"))}
        </section>
      )}
      {tab === 5 && (
        <section>
          <h2>Возврат к VPN</h2>
          <p>
            Знаменатель — регистрации и DEMO с завершённым днём наблюдения.
            Числитель — аккаунты с подтверждённым подключением в этот день.
            Повторные подключения за день считаются один раз.
          </p>
          {table(
            ["Когорта", "D1", "D3", "D7", "D14", "D30"],
            [all, ...campaigns, ...group("plan"), ...days].map((g) => [
              g.key,
              ...["1", "3", "7", "14", "30"].map((k) => cohort(g, k)),
            ]),
          )}
        </section>
      )}
      {tab === 6 && (
        <section>
          <h2>Экономика</h2>
          <p>
            Валовая выручка с подарками. CAC по первым подпискам. ARPU по
            аккаунтам с событиями. LTV по зарегистрированным пользователям за
            завершённые периоды, только подписки. Окупаемость — первый день,
            когда выручка от подписок когорты регистраций покрыла расход
            периода, до D89.
          </p>
          {table(
            [
              "Срез",
              "CPC",
              "CPI",
              "CPA VPN",
              "CAC",
              "ROAS",
              "ARPU",
              "ARPPU",
              "LTV 30",
              "LTV 60",
              "LTV 90",
              "Окупаемость, день",
            ],
            [all, ...campaigns].map((g) => {
              const v = rates(g);
              return [
                g.key,
                n(v.cpc, 4),
                n(v.cpi, 4),
                n(v.cpa, 4),
                n(v.cac, 2),
                pc(v.roas),
                n(v.arpu, 2),
                n(v.arppu, 2),
                ...["30", "60", "90"].map((k) =>
                  g.ltv[k] ? n(ratio(...g.ltv[k]), 2) : "—",
                ),
                n(g.payback),
              ];
            }),
          )}
          <h3>По дням</h3>
          {summary(days)}
        </section>
      )}
      {tab === 7 && (
        <section>
          <h2>Подарочные сертификаты</h2>
          <p>
            Доход {n(all.giftRevenue, 2)} · средний чек{" "}
            {n(ratio(all.giftRevenue, event(all, "gift")), 2)} · ожидают
            активации {event(all, "gift") - event(all, "redeemed")}
          </p>
          {flow(gifts)}
          <p>
            Доставка и активация относятся к дате покупки. Последующие оплаты
            получателей не прибавляются к доходу от подарков.
          </p>
        </section>
      )}
      {tab === 8 && (
        <section>
          <h2>Качество атрибуции</h2>
          <p>
            Определён источник запусков · {known("install")}　Оплат ·{" "}
            {known("purchase")}
          </p>
          <p>
            Запуски без источника · {unknown ? event(unknown, "install") : 0}
            　Обновления · {event(all, "existing")}　События с меткой клика ·{" "}
            {all.eligible}
          </p>
          <p>
            Регистрации без источника ·{" "}
            {unknown ? event(unknown, "registration") : 0}　Первые оплаты без
            источника · {unknown ? event(unknown, "purchase") : 0}
          </p>
          <p>
            Разница между кликами и визитами для выбранного источника ·{" "}
            {all.spend === null ? "—" : all.clicks - event(all, "visit")}.
            Визиты включают повторные переходы. Разница сама по себе не
            подтверждает потерю трафика.
          </p>
          <p>
            Последний импорт ·{" "}
            {r.latest
              ? new Date(r.latest).toLocaleString("ru-RU")
              : "нет данных"}
          </p>
          {summary(sources)}
        </section>
      )}
    </>
  );
}
export default function Marketing() {
  const [tab, pick] = useState(0),
    [dates, setDates] = useState(period(7)),
    [q, set] = useState<Record<string, string>>({
      sandbox: "false",
      currency: "USD",
      model: "first",
      window: "30",
    });
  const [data, load] = useState<Report[]>(),
    [error, fail] = useState(false),
    [revision, refresh] = useState(0);
  const valid =
    Number.isFinite(Date.parse(dates.start)) &&
    Number.isFinite(Date.parse(dates.end)) &&
    dates.end >= dates.start &&
    Date.parse(dates.end) - Date.parse(dates.start) < 90 * 86400000;
  useEffect(() => {
    load(undefined);
    fail(false);
    if (!valid) return;
    const controller = new AbortController();
    Promise.all(
      [dates, previous(dates.start, dates.end)].map(async (range) => {
        const res = await fetch(
          "/dashboard/api/marketing/overview?" +
            new URLSearchParams({ ...q, ...range }),
          { signal: controller.signal, cache: "no-store" },
        );
        if (!res.ok) throw Error();
        return (await res.json()) as Report;
      }),
    )
      .then((value) => {
        if (!controller.signal.aborted) load(value);
      })
      .catch(() => {
        if (!controller.signal.aborted) fail(true);
      });
    return () => controller.abort();
  }, [dates, q, revision, valid]);
  const field = (key: string, name: string, items: Record<string, string>) => (
    <label key={key}>
      {name}
      <select
        value={q[key] || ""}
        onChange={(e) => set({ ...q, [key]: e.target.value })}
      >
        {Object.entries(items).map(([id, label]) => (
          <option key={id} value={id}>
            {label}
          </option>
        ))}
      </select>
    </label>
  );
  return (
    <>
      <header className="topbar">
        <a href="/dashboard/">
          <img src="/dashboard/logo.svg" width="236" alt="PrettyLisaVPN" />
        </a>
        {data?.[0].lab ? "Тестовый контур" : "PrettyLisaVPN"}
      </header>
      <main className="workspace marketing">
        <ReportNavigation current="marketing" />
        <h1>Маркетинг</h1>
        {(data?.[0].lab || q.sandbox === "true") && (
          <label>
            <input type="checkbox" checked={q.sandbox === "true"}
              onChange={(e) => set({ ...q, sandbox: String(e.target.checked), currency: e.target.checked ? "RUB" : "USD" })} />
            Тестовые платежи · без списаний
          </label>
        )}
        {q.sandbox === "true" && <p role="status">Sandbox · только тестовые оплаты подписок. Реальная выручка и расходы на рекламу исключены.</p>}
        <p>
          GMT+3 · {q.currency} · Сравнение с предыдущим равным периодом.
          Сегодняшние данные неполные.
        </p>
        <section>
          {[0, 1, 7, 14, 30, 60, 90].map((d) => (
            <button
              key={d}
              onClick={() =>
                setDates(period(d || 1, Date.now(), d === 0 ? 0 : 1))
              }
            >
              {d === 0 ? "Сегодня" : d === 1 ? "Вчера" : d + " дней"}
            </button>
          ))}
          <div className="mk-filters">
            {(["start", "end"] as const).map((k) => (
              <label key={k}>
                {k === "start" ? "Начало" : "Конец"}
                <input
                  type="date"
                  value={dates[k]}
                  onChange={(e) => setDates({ ...dates, [k]: e.target.value })}
                />
              </label>
            ))}
            {field("model", "Атрибуция", {
              first: "Первый переход",
              last: "Последний непрямой",
            })}
            {field("window", "Окно, дней", {
              "7": "7",
              "30": "30",
              "60": "60",
              "90": "90",
            })}
            {field("currency", "Валюта", { USD: "USD", RUB: "RUB" })}
            {Object.entries(filters).map(([k, name]) =>
              field(k, name, {
                "": "Все",
                ...Object.fromEntries(
                  [...(data?.[0].options[k] ?? []), q[k]]
                    .filter(Boolean)
                    .map((v) => [v, v]),
                ),
              }),
            )}
            <button
              onClick={() =>
                set({ currency: "USD", model: "first", window: "30" })
              }
            >
              Сбросить фильтры
            </button>
          </div>
        </section>
        <nav aria-label="Разделы маркетинга">
          {sections.map((v, i) => (
            <button key={v} aria-pressed={tab === i} onClick={() => pick(i)}>
              {v}
            </button>
          ))}
        </nav>
        {!valid ? (
          <p>Выберите от 1 до 90 дней.</p>
        ) : error ? (
          <p role="alert">
            Отчёт недоступен. Проверьте изоляцию, конфигурацию и права доступа.
          </p>
        ) : data ? (
          <>
            <Content
              r={data[0]}
              prior={data[1]}
              tab={tab}
              focus={(source, campaign) => {
                set({ ...q, source, campaign });
                pick(0);
              }}
            />
            {tab === 8 && (
              <MarketingImport
                key={dates.start + dates.end}
                start={dates.start}
                end={dates.end}
                configured={data[0].configured}
                refresh={() => refresh((x) => x + 1)}
              />
            )}
          </>
        ) : (
          <p>Загрузка…</p>
        )}
        <p>
          Прочерк означает отсутствие данных или знаменателя. Расходы
          учитываются по кампании и дате без распределения по устройствам,
          странам и тарифам.
        </p>
      </main>
    </>
  );
}
