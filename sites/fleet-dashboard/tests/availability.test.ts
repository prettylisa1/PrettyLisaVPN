import test from "node:test";
import assert from "node:assert/strict";
import { stabilityHistory, stabilityTotals, checkTotals, availabilityDescription, availabilityFill, combineAvailability, type AvailabilityHour, type AvailabilityStatus } from "../src/availability.ts";

const at = "2026-11-06T10:00:00Z";
const hour = (status: AvailabilityStatus, time = at, checks = 1): AvailabilityHour => ({ at: time, status, checks, modes: ["SYNTHETIC"] });
const node = (...history: AvailabilityHour[]) => ({ history });

test("one failed server occupies only its share, regardless of check frequency", () => {
  const [combined] = combineAvailability([node(hour("HEALTHY", at, 100)), node(hour("HEALTHY")), node(hour("FAILED"))]);
  assert.equal(combined.counts.HEALTHY, 2);
  assert.equal(combined.counts.FAILED, 1);
  assert.equal(combined.checks, 102);
  assert.equal(availabilityFill(combined), "linear-gradient(to top, #51d6ca 0.000% 66.667%, #c82b28 66.667% 100.000%)");
  assert.equal(availabilityDescription(combined), "Доступен: 2 из 3 · Сбой: 1 из 3");
});

test("fully healthy and fully failed selections keep their unambiguous colors", () => {
  assert.equal(availabilityFill(combineAvailability([node(hour("FAILED")), node(hour("FAILED"))])[0]), "#c82b28");
  assert.equal(availabilityFill(combineAvailability([node(hour("HEALTHY"))])[0]), "#51d6ca");
  assert.equal(availabilityFill(hour("FAILED")), undefined);
  assert.equal(availabilityDescription(hour("FAILED")), "Сбой");
});

test("unknown, pending and degraded portions never become a healthy or failed result", () => {
  const [combined] = combineAvailability([node(hour("HEALTHY")), node(hour("UNKNOWN")), node(hour("PENDING")), node(hour("DEGRADED"))]);
  assert.equal(combined.counts.FAILED, 0);
  assert.equal(availabilityFill(combined), "linear-gradient(to top, #51d6ca 0.000% 25.000%, #d7ad0d 25.000% 50.000%, #b7aec9 50.000% 75.000%, #e5def0 75.000% 100.000%)");
  assert.match(availabilityDescription(combined), /Нет подтверждения: 1 из 4/);
});

test("servers not yet registered do not dilute outages or inflate the denominator", () => {
  const [combined] = combineAvailability([node(hour("FAILED")), node(hour("NOT_REGISTERED"))]);
  assert.equal(availabilityFill(combined), "#c82b28");
  assert.equal(availabilityDescription(combined), "Сбой: 1 из 1 · Узел ещё не добавлен: 1");
  const [empty] = combineAvailability([node(hour("NOT_REGISTERED"))]);
  assert.equal(availabilityFill(empty), "#eeeef2");
  assert.equal(availabilityDescription(empty), "Узел ещё не добавлен: 1");
});

test("aligns by timestamp, treats missing hours as unknown and obeys selection", () => {
  const later = "2026-11-06T11:00:00Z";
  const first = node(hour("HEALTHY"), hour("FAILED", later));
  const second = node(hour("HEALTHY", "2026-11-06T11:00:00.000Z"));
  const combined = combineAvailability([first, second]);
  assert.equal(combined.length, 2);
  assert.equal(combined[0].counts.UNKNOWN, 1);
  assert.equal(combined[1].counts.HEALTHY, 1);
  assert.equal(combined[1].counts.FAILED, 1);
  assert.equal(availabilityFill(combineAvailability([second])[0]), "#51d6ca");
  assert.deepEqual(combineAvailability([]), []);
  assert.deepEqual(combineAvailability([node()]), []);
});

const measured = (...states: AvailabilityStatus[]) => ({
  ...hour("FAILED", at, states.length), measurements: states.map(status => ({ status })),
});

test("recovered hours keep the actual share on both timelines and in totals", () => {
  const half = measured("FAILED", "HEALTHY");
  const third = measured("FAILED", "FAILED", "HEALTHY");
  assert.match(availabilityFill(half)!, /50.000%/);
  assert.match(availabilityFill(third)!, /33.333%/);
  assert.equal(availabilityDescription(half), "Успешно: 1 из 2 (50%)");
  assert.equal(availabilityDescription(combineAvailability([node(third)])[0]), "Успешно: 1 из 3 (33,3%)");
  assert.deepEqual(checkTotals([{ history: [half, third], successful_hours: 0, known_hours: 1 }]), { passed: 2, total: 5 });
});

test("retries do not give one server extra weight in the combined timeline", () => {
  const [combined] = combineAvailability([node(measured("FAILED", "HEALTHY")), node(measured("HEALTHY"))]);
  assert.match(availabilityFill(combined)!, /75.000%/);
  assert.match(availabilityDescription(combined), /2 из 3 .*Доступен: 75%/);
  assert.match(availabilityFill(measured("UNKNOWN", "HEALTHY"))!, /#b7aec9/);
});

test("one server-hour stays healthy despite failed diagnostic attempts", () => {
  const result = {status:"HEALTHY", attempts:[{status:"FAILED"},{status:"HEALTHY"}]};
  const history: AvailabilityHour[] = [{at:"2026-12-21T12:00:00Z",status:"HEALTHY",checks:1,modes:["SYNTHETIC"],measurements:[result]}];
  const combined = combineAvailability([{history}])[0];
  assert.equal(combined.counts.HEALTHY,1);
  assert.equal(combined.counts.FAILED,0);
  assert.deepEqual(checkTotals([{history,known_hours:1,successful_hours:1}]),{passed:1,total:1});
});

test("retry hours stay available, totals exclude current and unregistered hours", () => {
  const values: AvailabilityHour[] = [
    {...hour("HEALTHY"),measurements:[{status:"HEALTHY",first_pass:false,clean:false}]},
    {...hour("HEALTHY"),measurements:[{status:"HEALTHY",first_pass:true,clean:true}]},
    hour("UNKNOWN"),hour("FAILED"),hour("NOT_REGISTERED"),hour("HEALTHY","2026-11-06T11:00:00Z"),
  ];
  const retry=stabilityHistory(values)[0];
  assert.equal(availabilityFill(retry),"#ed9b26");
  assert.equal(values[0].status,"HEALTHY");
  assert.deepEqual(stabilityTotals([node(...values)], "2026-11-06T11:05:00Z"), {total:4,available:2,immediate:1,clean:1,unknown:1});
  assert.equal(combineAvailability([node(retry),node(values[1])])[0].counts.RETRY,1);
});
