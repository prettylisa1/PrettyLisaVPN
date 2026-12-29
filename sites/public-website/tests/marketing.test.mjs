import test from "node:test";
import assert from "node:assert/strict";
import { androidLink, start, tags } from "../src/marketing.mjs";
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

test("direct APK claims cannot cross packages or inject an intent", () => {
  const id = "843974cb-096a-47ac-9f18-81dc725254a3";
  for (const [origin, suffix] of [
    ["http://127.0.0.1:18761", ".lab"],
    ["https://test.prettylisavpn.com", ".dev"],
    ["https://prettylisavpn.com", ""],
  ]) {
    assert.ok(androidLink(id, origin).endsWith("package=com.prettylisavpn.android" + suffix + ";end"));
    assert.equal(androidLink(id + ";end", origin), null);
  }
  assert.equal(androidLink(id, "https://prettylisavpn.com.example.org"), null);
});

test("production waits for explicit backend opt-in before using storage", async () => {
  const original = globalThis.fetch;
  try {
    globalThis.location = { origin: "https://prettylisavpn.com" };
    globalThis.fetch = async (url, opts) => {
      assert.equal(url, "/api/web/billing/marketing/status");
      assert.equal(opts.credentials, "omit");
      return { ok: false };
    };
    await start();
  } finally {
    globalThis.fetch = original;
    delete globalThis.location;
  }
});
