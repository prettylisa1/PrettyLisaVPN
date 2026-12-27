import test from "node:test";
import assert from "node:assert/strict";
import { matrix, percent, type Row } from "../src/routeQuality.ts";

test("aggregate actual attempt counts across platforms, retain direct routes", () => {
  const row: Row = {
    method: "wireguard",
    platform: "ANDROID",
    mode: "all",
    relay: "—",
    exit: "nl",
    success: 1,
    failed: 0,
    errors: {},
    mean: 1,
    p95: 1,
  };
  const m = matrix([
    row,
    { ...row, platform: "IOS", success: 0, failed: 3 },
    { ...row, relay: "ru" },
  ]);
  assert.deepEqual(m.cells.get("—/nl"), { ok: 1, failed: 3 });
  assert.equal(m.cells.size, 2);
  assert.equal(percent(1, 3), "25%");
  assert.equal(percent(0, 0), "—");
});
