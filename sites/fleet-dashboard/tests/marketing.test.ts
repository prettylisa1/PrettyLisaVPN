import test from "node:test";
import assert from "node:assert/strict";
import {
  csv,
  rates,
  period,
  previous,
  type Group,
} from "../src/marketingMetrics.ts";

test("Moscow boundaries and prior interval", () => {
  const now = Date.parse("2026-12-31T21:00:00Z");
  assert.deepEqual(period(7, now), { start: "2026-12-25", end: "2026-12-31" });
  assert.deepEqual(previous("2026-12-25", "2026-12-31"), {
    start: "2026-12-18",
    end: "2026-12-24",
  });
});
test("missing spend never yields free acquisitions", () => {
  const row = {
    spend: null,
    events: { purchase: 2 },
    users: 5,
    payers: 2,
    clicks: 10,
    revenue: 8,
  } as Group;
  assert.equal(rates(row).cac, null);
  const v = rates({ ...row, spend: 4 });
  assert.equal(v.cac, 2);
  assert.equal(v.roas, 2);
  assert.equal(v.cpi, null);
});
test("marketing CSV neutralizes formulas and quotes", () => {
  assert.equal(csv([["=1+1", 'a"b']]), '\ufeff"\'=1+1";"a""b"');
});
