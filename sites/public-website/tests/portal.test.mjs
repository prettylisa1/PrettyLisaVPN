import test from "node:test";
import assert from "node:assert/strict";
import { providerURL, withPromotion } from "../src/portal.mjs";
import { pages } from "../src/pages.mjs";
import { portalCopy } from "../src/portal-copy.mjs";

test("all six portal languages include recurring consent, cancellation and recovery", () => {
  const keys = Object.keys(portalCopy.en).sort();
  for (const lang of ["ru", "en", "de", "fr", "es", "zh-CN"]) {
    assert.deepEqual(Object.keys(portalCopy[lang]).sort(), keys);
    assert.ok(
      Object.values(portalCopy[lang]).every(
        (value) => typeof value === "string" && value.length > 0,
      ),
    );
  }
});

test("authenticated API checkout URLs remain opaque and HTTPS", () => {
  for (const value of [
    "https://checkout.provider.example/pay/%2f?z=1&a=two%20words",
    "https://platigate.net/?id=abc&mh=merchant",
    "https://pay.platega.io?token=opaque",
  ]) assert.equal(providerURL(value), value);
  for (const value of [
    "http://checkout.provider.example/pay", "javascript:alert(1)",
    "https://secret@checkout.provider.example/pay", "https://checkout.provider.example:444/pay",
    "https://checkout.provider.example/pay#token", "https:///checkout.provider.example/pay",
    "https://checkout.provider.example/\nsecret", " https://checkout.provider.example/",
    "https://checkout.provider.example/\\other", "/relative", null, 42,
  ]) assert.throws(() => providerURL(value));
});

test("return pages load the authenticated portal rather than assert payment success", () => {
  for (const path of [
    "/account/",
    "/account/unavailable/",
    "/account/success/",
    "/account/failure/",
  ]) {
    const html = pages().get(path);
    assert.ok(html.includes("data-portal"));
    assert.ok(!html.includes("status=CONFIRMED"));
    assert.ok(!html.includes("card_number"));
  }
});


test("payment buttons never name the external provider", () => {
  for (const copy of Object.values(portalCopy))
    for (const key of ["pay", "buy", "renew", "openBank", "returnAppButton"])
      assert.doesNotMatch(copy[key], /platega/i);
});

test("a one-month code does not replace a year quoted as one unit or another checkout policy", () => {
  const base = {campaign:"base",routes:["BANK_CARD"],packages:[
    {package:0,months:1,term:1,unit:"month",total:39900},
    {package:1,months:3,term:3,unit:"month",total:99900},
    {package:2,months:1,term:12,unit:"year",total:349900},
  ]};
  const offer = {campaign:"discount",routes:["SBP"],packages:[
    {package:0,months:1,term:1,unit:"month",code:"FREE",total:0}
  ]};
  const result = withPromotion(base,offer,"FREE");
  assert.deepEqual(result.packages.map(p => p.total),[0,99900,349900]);
  assert.equal(result.packages[2].originalOffer,base);
  assert.equal(result.packages[0].originalOffer,undefined);
  assert.equal(offer.packages.length,1);
  assert.equal(base.packages[0].total,39900);
});
