import test from "node:test";
import assert from "node:assert/strict";
import { paymentSeries, readPaymentHistory, type PaymentHistory } from "../src/payments.ts";

function fixture(): PaymentHistory {
  return { schema: 1, plan: "ALL", timezone: "GMT+3", updated_at: "2026-12-12T10:00:00Z", from_date: "2026-12-11", through_date: "2026-12-12", partial_date: "2026-12-12", points: [
    { date: "2026-12-11", first_count: 0, repeat_count: 0, amount_minor: { RUB: { first: 0, repeat: 0 }, USD: { first: 0, repeat: 0 } } },
    { date: "2026-12-12", first_count: 1, repeat_count: 2, amount_minor: { RUB: { first: 19999, repeat: 1 }, USD: { first: 0, repeat: 299 } } },
  ] };
}
test("payment count is separate from currency totals; cents and zero survive", () => {
  const data = readPaymentHistory(fixture());
  assert.deepEqual(paymentSeries(data).map(s => s.values), [[0, 1], [0, 2]]);
  assert.deepEqual(paymentSeries(data, "RUB").map(s => s.values), [[0, 199.99], [0, 0.01]]);
  assert.deepEqual(paymentSeries(data, "USD").map(s => s.values), [[0, 0], [0, 2.99]]);
  assert.equal(paymentSeries(data)[1].dashed, true);
});
test("payment history rejects missing days, mixed dates, malformed counts and amounts", () => {
  for (const mutate of [
    (d: PaymentHistory) => { d.points.pop(); },
    (d: PaymentHistory) => { d.points[1].date = "2026-12-13"; },
    (d: PaymentHistory) => { d.points[0].first_count = -1; },
    (d: PaymentHistory) => { d.points[0].first_count = 1; },
    (d: PaymentHistory) => { d.points[1].amount_minor.RUB.first = 1.5; },
    (d: PaymentHistory) => { d.updated_at = "2026-12-12T21:00:00Z"; },
  ]) { const data = fixture(); mutate(data); assert.throws(() => readPaymentHistory(data)); }
  assert.throws(() => readPaymentHistory(null));
});

test("gift sales appear once in counts and RUB only, with complete daily data", () => {
  const data = fixture();
  Object.assign(data.points[0], { gift_count: 0, gift_rub_minor: 0, gift_estimated_count: 0 });
  assert.throws(() => readPaymentHistory(data));
  Object.assign(data.points[1], { gift_count: 2, gift_rub_minor: 99999, gift_estimated_count: 1 });
  const report = readPaymentHistory(data);
  assert.deepEqual(paymentSeries(report).map(s => s.values), [[0, 1], [0, 2], [0, 2]]);
  assert.deepEqual(paymentSeries(report, "RUB")[2].values, [0, 999.99]);
  assert.equal(paymentSeries(report, "USD").length, 2);
  data.points[1].gift_estimated_count = 3;
  assert.throws(() => readPaymentHistory(data));
});
