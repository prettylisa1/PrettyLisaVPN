import { readFileSync, readdirSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { languages } from "./i18n";

describe("Chrome manifest locales", () => {
  it("exposes each supported UI language to the Store with valid metadata", () => {
    const manifest = JSON.parse(readFileSync("public/manifest.json", "utf8"));
    const locales = languages.map(({ code }) =>
      code === "zh" ? "zh_CN" : code,
    );
    expect(readdirSync("public/_locales").sort()).toEqual(locales.sort());
    expect(locales).toContain(manifest.default_locale);
    for (const locale of locales) {
      const messages = JSON.parse(
        readFileSync(`public/_locales/${locale}/messages.json`, "utf8"),
      );
      for (const value of [manifest.description, manifest.name]) {
        const key = /^__MSG_(\w+)__$/.exec(value)?.[1];
        expect(key).toBeTruthy();
        expect(messages[key!].message.trim().length).toBeGreaterThan(0);
      }
      expect(manifest.name).toBe("__MSG_extensionName__");
      expect(manifest.action.default_title).toBe("PrettyLisaVPN");
      expect(messages.extensionName.message).toMatch(
        /Chrome.* — PrettyLisaVPN$/,
      );
      expect(messages.extensionName.message.length).toBeLessThanOrEqual(75);
      expect(messages.extensionDescription.message).toContain("15");
      expect(messages.extensionDescription.message.length).toBeLessThanOrEqual(
        132,
      );
    }
  });
});
