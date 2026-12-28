import test from "node:test";
import assert from "node:assert/strict";
import { tags } from "../src/marketing.mjs";
test("use stable ID and omit click identifiers by default", () => {
  const p = new URLSearchParams(
    "utm_source=Google&utm_campaign=ru&utm_id=42&gclid=abc&email=private&promo=gift",
  );
  const t = tags(p, false);
  assert.equal(t.source, "google");
  assert.equal(t.campaign, "42");
  assert.equal(t.click_id, undefined);
  assert.equal(t.email, undefined);
  assert.equal(t.promo, undefined);
  assert.equal(tags(p, true).click_id, "abc");
});
test("ignore URLs and unrelated click IDs", () => {
  const t = tags(
    new URLSearchParams(
      "utm_source=telegram&utm_content=https://example.org&gbraid=abc",
    ),
    true,
  );
  assert.equal(t.content, undefined);
  assert.equal(t.click_id, undefined);
  assert.equal(
    tags(new URLSearchParams(), false, "google.com").source,
    "organic",
  );
});
