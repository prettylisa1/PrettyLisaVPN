import { useState } from "react";
type Batch = {
  fingerprint: string;
  rows: number;
  saved: boolean;
  preview: {
    day: string;
    campaign: string;
    name: string;
    cost: string;
    currency: string;
    clicks: number;
    impressions: number;
  }[];
};
export default function MarketingImport({
  start,
  end,
  configured,
  refresh,
}: {
  start: string;
  end: string;
  configured: boolean;
  refresh: () => void;
}) {
  const [data, update] = useState(""),
    [batch, preview] = useState<Batch>(),
    [message, set] = useState(""),
    [busy, wait] = useState(false);
  const [channel, select] = useState("csv");
  async function send(confirm?: string) {
    wait(true);
    set("");
    try {
      const response = await fetch("/dashboard/api/marketing/imports", {
        method: "POST",
        cache: "no-store",
        headers: {
          "Content-Type": "application/json",
          "X-PrettyLisaVPN-Action": "campaigns",
        },
        body: JSON.stringify({
          channel,
          start,
          end,
          data: channel === "csv" ? data : "",
          confirm,
        }),
      });
      if (!response.ok) throw Error();
      const b: Batch = await response.json();
      if (confirm) {
        set(b.saved ? "Данные обновлены" : "Этот набор уже загружен");
        preview(undefined);
        refresh();
      } else preview(b);
    } catch {
      preview(undefined);
      set(
        "Не удалось загрузить данные. Проверьте доступ, формат и даты. Если данные изменились, повторите просмотр.",
      );
    } finally {
      wait(false);
    }
  }
  return (
    <section>
      <h2>Загрузка расходов</h2>
      <p>
        Google Ads API ·{" "}
        {configured
          ? "настройки заданы, доступ проверяется при запросе"
          : "нет настроек на сервере"}
      </p>
      <fieldset disabled={busy}>
        <select
          value={channel}
          aria-label="Источник импорта"
          onChange={(e) => {
            select(e.target.value);
            preview(undefined);
            set("");
          }}
        >
          <option value="csv">CSV</option>
          <option value="google" disabled={!configured}>
            Google Ads · {start} — {end}
          </option>
        </select>
        {channel === "csv" && (
          <>
            <p>
              Одна строка на день, источник и ID кампании. Дата ГГГГ-ММ-ДД,
              десятичная точка. rate — рублей за доллар за день, можно оставить
              пустым.
            </p>
            <code>
              day,source,campaign,name,impressions,clicks,cost,currency,rate
            </code>
            <input
              type="file"
              accept=".csv"
              aria-label="CSV расходов"
              onChange={async (e) => {
                preview(undefined);
                const file = e.target.files?.[0];
                update("");
                if (file && file.size <= 750000) update(await file.text());
                else set("Максимум 750 КБ");
              }}
            />
          </>
        )}
        <button
          disabled={channel === "csv" && !data}
          onClick={() => void send()}
        >
          Предпросмотр
        </button>
        {batch && (
          <>
            <p>
              Строк в наборе — {batch.rows}. Показаны первые 20. Совпадения по
              дате, источнику и ID будут заменены.
            </p>
            <div className="mk-scroll">
              <table>
                <thead>
                  <tr>
                    {[
                      "Дата",
                      "ID",
                      "Кампания",
                      "Показы",
                      "Клики",
                      "Расход",
                    ].map((s) => (
                      <th key={s}>{s}</th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {batch.preview.map((r, i) => (
                    <tr key={i}>
                      <td>{r.day}</td>
                      <td>{r.campaign}</td>
                      <td>{r.name}</td>
                      <td>{r.impressions}</td>
                      <td>{r.clicks}</td>
                      <td>
                        {r.cost} {r.currency}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <button onClick={() => void send(batch.fingerprint)}>
              Подтвердить импорт
            </button>
          </>
        )}
      </fieldset>
      <p role="status">{busy ? "Загрузка…" : message}</p>
    </section>
  );
}
