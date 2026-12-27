import { useState } from "react";
import AnalyticsChart from "./AnalyticsChart";
import { paymentSeries, type Currency, type PaymentHistory } from "./payments";

const definition = "Первая — первая успешная оплата подписки аккаунтом за всю сохранённую историю, независимо от валюты, периода и фильтра тарифа. Все последующие оплаты, включая автоматические списания, — повторные. Считаются платежи, а не уникальные плательщики. Тестовые аккаунты, sandbox, неуспешные операции и действия без списания исключены. День — дата подтверждения и применения оплаты сервером, GMT+3. Фильтр тарифа относится к купленному тарифу.";

export default function PaymentCharts({ data }: { data?: PaymentHistory }) {
  const [currency, setCurrency] = useState<Currency>("RUB");
  if (!data) return <section className="panel"><h2>Оплаты</h2><p>Статистика оплат пока недоступна на сервере. Это не означает отсутствие оплат.</p></section>;
  const dates = data.points.map(point => point.date);
  const estimated = data.points.reduce((sum, point) => sum + (point.gift_estimated_count ?? 0), 0);
  const gifts = data.points[0]?.gift_count === undefined
    ? " Данные о продажах сертификатов недоступны."
    : " Сертификаты — оплаченные заказы Premium в рублях. Продажа учитывается один раз при подтверждении оплаты и не влияет на первую и повторные оплаты подписки. Отправка и активация не добавляют продаж."
      + (estimated ? ` Для старых заказов без времени оплаты использована дата создания. Таких заказов за период — ${estimated}.` : "");
  return <>
    <AnalyticsChart title="Количество оплат" dates={dates} series={paymentSeries(data)} partialDate={data.partial_date} fractionDigits={0} explanation={definition + gifts} />
    <AnalyticsChart title={`Сумма оплат · ${currency === "RUB" ? "₽" : "$"}`} dates={dates} series={paymentSeries(data, currency)} partialDate={data.partial_date} unit={currency === "RUB" ? " ₽" : " $"} fractionDigits={2}
      controls={<div className="chart-switch" role="group" aria-label="Валюта оплат">{(["RUB", "USD"] as const).map(value => <button key={value} aria-pressed={currency === value} onClick={() => setCurrency(value)}>{value === "RUB" ? "Рубли · ₽" : "Доллары · $"}</button>)}</div>}
      explanation={`${definition}${gifts} Суммы до комиссий и без вычитания возвратов: это объём успешных оплат, не чистый доход. Рубли и доллары показываются отдельно, без конвертации. Обновление раз в минуту; текущий день неполный.`} />
  </>;
}
