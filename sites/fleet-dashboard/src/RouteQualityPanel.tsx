import { useState } from "react";
import { methodName } from "./connectionMethods";
import {
  matrix,
  percent,
  periods,
  type Period,
  type Quality,
} from "./routeQuality";
import { date } from "./time";

export default function RouteQuality({
  data,
  generatedAt,
}: {
  data: Quality;
  generatedAt: string;
}) {
  const [period, setPeriod] = useState<Period>("24h");
  const [method, setMethod] = useState("");
  const { rows, omitted, trend } = data.periods[period];
  const visible = rows.filter((r) => !method || method === r.method);
  const methods = Array.from(new Set(rows.map((r) => r.method))).sort();
  const { exits, relays, cells } = matrix(visible);
  const success = visible.reduce((n, r) => n + r.success, 0);
  const failed = visible.reduce((n, r) => n + r.failed, 0);
  return (
    <section className="panel analytics-chart route-quality">
      <div className="section-title">
        <div>
          <h2>Качество подключений</h2>
          <p>
            Пользовательские сессии · {success} успешных · {failed} ошибок ·{" "}
            {percent(success, failed)}
          </p>
        </div>
        <select
          aria-label="Период для качества подключений"
          value={period}
          onChange={(e) => {
            setPeriod(e.target.value as Period);
            setMethod("");
          }}
        >
          {Object.entries(periods).map(([key, name]) => (
            <option value={key} key={key}>
              {name}
            </option>
          ))}
        </select>
        <select
          aria-label="Протокол для матрицы"
          value={method}
          onChange={(e) => setMethod(e.target.value)}
        >
          <option value="">Все протоколы</option>
          {methods.map((m) => (
            <option key={m} value={m}>
              {methodName(m)}
            </option>
          ))}
        </select>
      </div>
      <p className="metric-definition">
        Успех подтверждает проверка выхода. Длительность от запроса до
        подтверждения в секундах. За период по всем протоколам исключено попыток
        без однозначного результата, включая незавершённые и отменённые —{" "}
        {omitted}.
      </p>
      <h3>Динамика по всем протоколам</h3>
      <div className="route-trend">
        {trend.map(([ok, err], i) => {
          const start = date(
            new Date(
              Date.parse(generatedAt) -
                (trend.length - i) *
                  { "1h": 300, "24h": 3600, "7d": 86400, "30d": 86400 }[
                    period
                  ] *
                  1000,
            ).toISOString(),
          );
          return (
            <div
              key={i}
              tabIndex={0}
              title={start + " · " + ok + " из " + (ok + err)}
              aria-label={start + " · " + ok + " из " + (ok + err)}
            >
              <span
                style={{
                  height: ok + err ? (100 * ok) / (ok + err) + "%" : "0",
                }}
              />
              <small>{percent(ok, err)}</small>
            </div>
          );
        })}
      </div>
      <h3>Ретранслятор → выход</h3>
      {!visible.length ? (
        <p>Нет завершённых попыток за выбранный период.</p>
      ) : (
        <>
          <div className="service-table-wrap">
            <table className="service-table">
              <thead>
                <tr>
                  <th>Вход</th>
                  {exits.map((n) => (
                    <th key={n}>{n}</th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {relays.map((r) => (
                  <tr key={r}>
                    <th>{r === "—" ? "Напрямую" : r}</th>
                    {exits.map((n) => {
                      const c = cells.get(r + "/" + n);
                      return c ? (
                        <td
                          key={n}
                          style={{
                            backgroundColor:
                              c.ok >= 9 * c.failed
                                ? "#dcfce7"
                                : c.ok >= c.failed
                                  ? "#fef3c7"
                                  : "#fee2e2",
                            color: "#241544",
                          }}
                        >
                          {percent(c.ok, c.failed)}
                          <br />
                          {c.ok}/{c.ok + c.failed}
                        </td>
                      ) : (
                        <td key={n}>—</td>
                      );
                    })}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <details open>
            <summary>Подключения по маршрутам · {visible.length}</summary>
            <div className="service-table-wrap">
              <table className="service-table">
                <thead>
                  <tr>
                    {[
                      "Вход",
                      "Выход",
                      "Способ",
                      "Платформа",
                      "Режим",
                      "Успех",
                      "Доля",
                      "Среднее, с",
                      "P95, с",
                      "Ошибки",
                    ].map((s) => (
                      <th key={s}>{s}</th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {visible.map((r, i) => (
                    <tr key={i}>
                      <td>{r.relay}</td>
                      <td>{r.exit}</td>
                      <td>{methodName(r.method)}</td>
                      <td>{r.platform}</td>
                      <td>
                        {r.mode === "include"
                          ? "Выбранное"
                          : r.mode === "all"
                            ? "Весь трафик"
                            : r.mode}
                      </td>
                      <td>
                        {r.success}/{r.success + r.failed}
                      </td>
                      <td>{percent(r.success, r.failed)}</td>
                      <td>{r.mean ?? "—"}</td>
                      <td>{r.p95 ?? "—"}</td>
                      <td>
                        {Object.entries(r.errors)
                          .map(([code, n]) => code + " × " + n)
                          .join(", ") || "—"}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </details>
        </>
      )}
      <h3>Карантин по пользовательским ошибкам · вся сеть</h3>
      {data.quarantine.length === 0 && <p>Нет маршрутов в общем карантине.</p>}
      {data.quarantine.map((r, i) => (
        <p key={i}>
          {methodName(r.method)} · {r.relay} → {r.exit} · ошибки на нескольких
          устройствах · до {date(r.until)}
        </p>
      ))}
      <details>
        <summary>
          Контрольные проверки маршрутов за последний час · {data.checks.length}
        </summary>
        <div className="service-table-wrap">
          <table className="service-table">
            <thead>
              <tr>
                <th>Время</th>
                <th>Вход</th>
                <th>Выход</th>
                <th>Способ</th>
                <th>Статус</th>
                <th>Результат</th>
              </tr>
            </thead>
            <tbody>
              {data.checks.map((c, i) => (
                <tr key={i}>
                  <td>{date(c.at)}</td>
                  <td>{c.relay}</td>
                  <td>{c.exit}</td>
                  <td>{methodName(c.method)}</td>
                  <td>{c.status}</td>
                  <td>{c.code}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </details>
    </section>
  );
}
