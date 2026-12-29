// Enabled explicitly by the production API. Never persist the landing URL or read auth, payment or gift parameters.
const label = /^[a-zA-Z0-9_-]{1,80}$/;
export function tags(params, consent, referrer = "") {
  const read = (key) =>
    label.test(params.get(key) ?? "") ? params.get(key) : undefined;
  const kind = ["gclid", "gbraid", "wbraid"].find((key) =>
    /^[a-zA-Z0-9_.~-]{1,256}$/.test(params.get(key) ?? ""),
  );
  const source =
    read("utm_source")?.slice(0, 48).toLowerCase() ||
    (kind
      ? "google"
      : /^(www\.)?(google\.[a-z.]+|yandex\.[a-z.]+|bing\.com)$/.test(referrer)
        ? "organic"
        : referrer
          ? "referral"
          : "direct");
  return {
    source,
    campaign:
      read("utm_id") || read("campaignid") || read("utm_campaign") || "unknown",
    medium: read("utm_medium"),
    content: read("utm_content"),
    term: read("utm_term"),
    group: read("adgroupid"),
    ...(consent && kind && source === "google"
      ? { consent: true, click_kind: kind, click_id: params.get(kind) }
      : {}),
  };
}

async function post(path, body) {
  const res = await fetch("/api/web/billing/marketing/" + path, {
    method: "POST",
    credentials: "same-origin",
    cache: "no-store",
    redirect: "error",
    keepalive: true,
    referrerPolicy: "no-referrer",
    headers: { "Content-Type": "application/json", "X-PrettyLisa-Web": "1" },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(5000),
  });
  if (!res.ok) throw Error("marketing unavailable");
  return res.json();
}

export function androidLink(code, origin) {
  const lab = origin === "http://127.0.0.1:18761";
  const live = origin === "https://prettylisavpn.com";
  if (!lab && !live && origin !== "https://test.prettylisavpn.com") return null;
  if (!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(code)) return null;
  const host = live ? "prettylisavpn.com" : "test.prettylisavpn.com";
  const suffix = lab ? ".lab" : live ? "" : ".dev";
  return `intent://${host}/open-android/?claim=${code}#Intent;scheme=https;package=com.prettylisavpn.android${suffix};end`;
}

export async function start() {
  const lab = location.origin === "http://127.0.0.1:18761";
  const production = location.origin === "https://prettylisavpn.com";
  if (!lab && !production && location.hostname !== "test.prettylisavpn.com") return;
  if (production) {
    const status = await fetch("/api/web/billing/marketing/status", {
      credentials: "omit", redirect: "error", cache: "no-store",
      referrerPolicy: "no-referrer", signal: AbortSignal.timeout(3000),
    });
    if (!status.ok || (await status.json()).enabled !== true) return;
  }
  const params = new URLSearchParams(location.search);
  const storage = "plv-attribution-v1";
  let history = JSON.parse(localStorage.getItem(storage) || "[]")
    .filter((x) => x.at > Date.now() - 90 * 86400000)
    .slice(-19);
  let host = "";
  try {
    host = new URL(document.referrer).hostname;
  } catch {
    /* no referrer */
  }
  const lang = document.documentElement.lang.split("-")[0];
  const fields = tags(params, false, host === location.hostname ? "" : host);
  const current = history.at(-1);
  const newVisit =
    !current ||
    (fields.source !== "direct" &&
      (current.key !== JSON.stringify([fields.source, fields.campaign]) ||
        !sessionStorage.getItem("plv-visit"))) ||
    !sessionStorage.getItem("plv-visit") ||
    current.at < Date.now() - 86400000;
  const id = newVisit ? crypto.randomUUID() : current.id;
  if (newVisit) {
    const consent =
      ["gclid", "gbraid", "wbraid"].some((k) => params.has(k)) &&
      window.confirm(
        lang === "ru"
          ? "Разрешить сохранить идентификатор рекламного клика на тестовом сервере до 30 дней для проверки атрибуции? Отказ не влияет на сервис."
          : "Allow the test server to store the ad click ID for attribution for up to 30 days? Optional.",
      );
    await post("visit", {
      id,
      lang,
      ...tags(params, consent, host === location.hostname ? "" : host),
    });
    history.push({
      id,
      at: Date.now(),
      key: JSON.stringify([fields.source, fields.campaign]),
    });
    localStorage.setItem(storage, JSON.stringify(history));
    sessionStorage.setItem("plv-visit", id);
  }
  let binding;
  const bind = () => {
    if (!binding)
      binding = Promise.allSettled(
        history.map((x) => post("bind", { id: x.id })),
      ).finally(() => {
        binding = undefined;
      });
    return binding;
  };
  const track = (event, platform = "web", version = "unknown") =>
    post("event", {
      event,
      touch: id,
      id: crypto.randomUUID(),
      platform,
      version,
    }).catch(() => {});
  window.addEventListener("plv-account", () => void bind());
  window.addEventListener("plv-checkout", () => void track("checkout"));
  window.addEventListener(
    "plv-gift-checkout",
    () => void track("gift_checkout"),
  );
  if (/\/(account|gifts)\//.test(location.pathname)) void bind();
  if (document.querySelector("[data-gifts]")) {
    void track("gift_view");
    document.addEventListener("change", (e) => {
      if (e.target.name === "term") void track("gift_term");
    });
  }
  const apk = document.querySelector('a[href="/downloads/android.apk"]');
  async function offerOpen() {
    if (!apk) return;
    document.getElementById("open-installed")?.remove();
    document.getElementById("copy-install-code")?.remove();
    const { code } = await post("claim", { id });
    if (!/^[0-9a-f-]{36}$/.test(code)) return;
    const link = document.createElement("a");
    link.id = "open-installed";
    link.className = "text-link";
    link.textContent =
      {
        ru: "Приложение установлено — открыть",
        de: "Installierte App öffnen",
        es: "Abrir aplicación instalada",
        fr: "Ouvrir l’application installée",
        zh: "打开已安装的应用",
      }[lang] || "Open installed app";
    const url = androidLink(code, location.origin);
    if (!url) return;
    link.href = url;
    apk.after(link);
    const copy = document.createElement("button");
    copy.type = "button";
    copy.id = "copy-install-code";
    copy.className = "text-link";
    copy.textContent = lang === "ru" ? "Скопировать код установки на 30 минут" : "Copy installation code (30 min)";
    copy.onclick = async () => {
      try {
        await navigator.clipboard.writeText("plv-install:" + code);
        copy.textContent = lang === "ru" ? "В приложении выберите «Вставить код установки»" : "Choose Paste installation code in the app";
      } catch {
        copy.textContent = lang === "ru" ? "Откройте приложение по ссылке выше" : "Use the open link above";
      }
    };
    link.after(copy);
    setTimeout(() => { link.remove(); copy.remove(); }, 30 * 60 * 1000);
  }
  if (apk && sessionStorage.getItem("plv-apk") === id) void offerOpen().catch(() => {});
  document.addEventListener(
    "click",
    (e) => {
      const a = e.target.closest("a[href]");
      if (!a) return;
      const target = new URL(a.href, location.href);
      const platform =
        target.hostname === "chromewebstore.google.com"
          ? "chrome"
          : target.origin === location.origin &&
            {
              "/downloads/android.apk": "android",
              "/downloads/windows.exe": "windows",
            }[target.pathname];
      if (!platform) return;
      const version = document
        .querySelector("[data-version]")
        ?.textContent.trim()
        .match(/\d+\.\d+\.\d+/)?.[0];
      void track("download", platform, version);
      if (platform === "android") {
        sessionStorage.setItem("plv-apk", id);
        void offerOpen().catch(() => {});
      }
    },
    true,
  );
  if (apk && "PerformanceObserver" in window) {
    const observer = new PerformanceObserver((list) => {
      for (const entry of list.getEntries())
        if (entry.name === apk.href && entry.transferSize > 0)
          void track("file_request", "android");
    });
    observer.observe({ type: "resource" });
  }
}
