import { setHeaderSession } from "./header-session.mjs";
import { portalCopy } from "./portal-copy.mjs";
import {
  cachedPrices,
  browserCheckoutContext,
  checkoutAvailable,
  formatMonthlyPrice,
  purchasePresentation,
} from "./pricing.mjs";

const planEmoji = { DEMO: "⏳", FREE: "🕊️", PREMIUM: "⭐", PLATINUM: "💎" };

// Only use redirect_url from the authenticated billing API, never a URL parameter.
export function providerURL(raw) {
  if (typeof raw !== "string" || raw.length > 2048 || /[\u0000-\u0020\u007f\\]/.test(raw))
    throw new Error("PAYMENT_URL_NOT_ALLOWED");
  const url = new URL(raw);
  if (!/^https:\/\/[^/]/i.test(raw) || url.protocol !== "https:" || !url.hostname ||
      url.port || url.username || url.password || url.hash)
    throw new Error("PAYMENT_URL_NOT_ALLOWED");
  return raw;
}

// Only match a choice returned by the one-time exchange against fresh server prices.
export function matchNativeCard(campaign, id, currency) {
  return campaign?.packages.find(item => !item.recurring && item.total > 0 &&
    id === [campaign.campaign.replaceAll("-", ""), item.package, item.total, currency].join("."));
}

// Single-term promotions can come from a different campaign than the tariff.
// Keep the original server quote and its checkout policy for every other term.
export function withPromotion(base, offer, code) {
  const packages = offer.packages.map(item => ({...item}));
  const matched = packages.find(item => item.code === code);
  const sameTerm = (a, b) => !!a.recurring === !!b.recurring &&
    (a.term && b.term ? a.term === b.term :
      a.months === b.months && (a.unit ?? "month") === (b.unit ?? "month"));
  if (base && base.campaign !== offer.campaign) {
    for (const item of base.packages) {
      const replacement = packages.find(other => sameTerm(item, other));
      if (!replacement) packages.push({...item, originalOffer: base});
      // USD is a read-only comparison. Never convert a RUB discount locally.
      else if (item.usd_preview && replacement.price === item.total)
        replacement.usd_preview ??= item.usd_preview;
    }
  }
  return {...offer, packages, applied: code, chosen: matched?.package};
}

export async function mountPortal(root) {
  const t = portalCopy[document.documentElement.lang] ?? portalCopy.en;
  const api = "/api/web/billing";
  const entryParams = new URLSearchParams(location.hash.slice(1));
  const androidEntry = entryParams.get("client") === "android";
  const chromeEntry = entryParams.get("client") === "chrome";
  const directEntry = entryParams.get("action") === "pay" && (androidEntry || chromeEntry);
  let autoPayClient = null;
  const entryKey = "prettylisa.android-entry";
  const returnKey = "prettylisa.android-return";
  let autoPay = false, androidReturn = androidEntry || /Android/i.test(navigator.userAgent), returnTimer, waitingSince = Date.now();
  try {
    if ((androidEntry || chromeEntry) && !directEntry) sessionStorage.removeItem(entryKey);
    if (chromeEntry) sessionStorage.removeItem(returnKey);
    if (directEntry) sessionStorage.setItem(entryKey, JSON.stringify({ at: Date.now(), client: chromeEntry ? "chrome" : "android" }));
    const entry = JSON.parse(sessionStorage.getItem(entryKey) ?? "null");
    autoPay = !!entry && Date.now() >= entry.at && Date.now() - entry.at < 600000;
    autoPayClient = autoPay ? (entry.client ?? "android") : null;
    androidReturn ||= autoPay && autoPayClient === "android";
    if (!autoPay) sessionStorage.removeItem(entryKey);
  } catch { /* Without recovery storage, do not automatically create a payment. */ }
  let nativeChoice;
  let checkoutContext, campaign, baseCampaign, selection, selectedRoute, intervalRoutes=[], contractMonths=1, offerSource = "";
  try { offerSource = sessionStorage.getItem("prettylisa.source") || ""; } catch {}
  const offerLanguage = document.documentElement.lang;
  const offerContext = () => ({source:offerSource,language:offerLanguage});
  const repeatLabel = ({ ru:"Автопродление", en:"Auto-renewal", es:"Renovación automática", fr:"Renouvellement automatique", de:"Automatische Verlängerung", zh:"自动续订" })[offerLanguage] || "Auto-renewal";
  const [, , invalidLabel] = ({
    ru: ["Промокод", "Применить", "Промокод недоступен"],
    en: ["Promo code", "Apply", "Code unavailable"],
    de: ["Aktionscode", "Anwenden", "Code nicht verfügbar"],
    es: ["Código promocional", "Aplicar", "Código no disponible"],
    fr: ["Code promo", "Appliquer", "Code indisponible"],
    zh: ["优惠码", "使用", "优惠码不可用"],
  })[document.documentElement.lang] ?? ["Promo code", "Apply", "Code unavailable"];
  let account,
    accountEmail,
    overview,
    timer,
    redirectedOperation,
    checkoutOperation,
    generation = 0,
    locked = false;
  let cancelRequested = new URLSearchParams(location.hash.slice(1)).get("action") === "cancel" || new URLSearchParams(location.search).get("action") === "cancel";
  let currency =
    new URLSearchParams(location.search).get("currency") === "USD"
      ? "USD"
      : "RUB";
  const languagePrefix = location.pathname.match(/^\/(en|de|fr|es|zh)\//)?.[1];
  const giftReturn = new URLSearchParams(location.search).get("gift");
  const intent = entryParams.get("intent");
  const giftOffer = intent && /^[a-f0-9-]{36}$/.test(intent) &&
    sessionStorage.getItem("gift-login:" + intent) === giftReturn &&
    JSON.parse(root.dataset.giftOffers || "[]").find(([, months]) => String(months) === giftReturn);
  const accountPath =
    (languagePrefix ? "/" + languagePrefix : "") + "/account/";
  const isPaymentUnavailable = () =>
    location.pathname === accountPath + "unavailable/" ||
    (location.pathname === accountPath + "success/" &&
      new URLSearchParams(location.search).get("preview") === "1");
  let returning =
    !isPaymentUnavailable() &&
    [accountPath + "success/", accountPath + "failure/"].includes(
      location.pathname,
    ) || (androidEntry && !directEntry && !cancelRequested);
  const candidate = new URLSearchParams(location.search).get("operation");
  let returnedOperation =
    returning &&
    /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(
      candidate ?? "",
    )
      ? candidate
      : null;
  const pagePath = () =>
    (isPaymentUnavailable() ? accountPath : location.pathname) +
    "?currency=" +
    currency +
    (returnedOperation ? "&operation=" + returnedOperation : "");
  const savedPrices = () => {
    try {
      return cachedPrices(localStorage);
    } catch {
      return null;
    }
  };
  const money = (p) =>
    new Intl.NumberFormat(document.documentElement.lang, {
      style: "currency",
      currency: p.currency,
    }).format(p.amount_minor / 100);
  const date = (raw) =>
    new Intl.DateTimeFormat(document.documentElement.lang, {
      dateStyle: "long",
      timeStyle: "short",
    }).format(new Date(raw));
  const el = (tag, value, className) => {
    const node = document.createElement(tag);
    if (value) node.textContent = value;
    if (className) node.className = className;
    return node;
  };
  const button = (label, action, primary = false) => {
    const node = el("button", label, primary ? "button" : "portal-secondary");
    node.type = "button";
    node.addEventListener("click", () => void guard(action));
    return node;
  };
  const notify = (message) => {
    root.querySelector("[role=alert]")?.remove();
    const node = el("p", message, "portal-error");
    node.role = "alert";
    root.append(node);
  };
  const guard = async (action) => {
    if (locked) return;
    locked = true;
    root.setAttribute("aria-busy", "true");
    try {
      await action();
    } catch (error) {
      if (error.code === "AUTH_INVALID") login();
      else if (androidReturn && error.code !== "otp_invalid" && error.status !== 429)
        checkoutError(t.pendingError);
      else
        notify(
          error.code === "otp_invalid"
            ? t.invalidCode
            : error.status === 429
              ? t.rateLimited
              : t.error,
        );
    } finally {
      locked = false;
      root.removeAttribute("aria-busy");
    }
  };
  async function request(path, body) {
    if (path === "/operations" && ["SUBSCRIBE","RENEW"].includes(body?.action))
      globalThis.dispatchEvent?.(new Event("plv-checkout"));
    const response = await fetch(api + path, {
      method: body === undefined ? "GET" : "POST",
      credentials: "same-origin",
      cache: "no-store",
      redirect: "error",
      headers: { "Content-Type": "application/json", "X-PrettyLisa-Web": "1",
        ...(path === "/overview" ? {"X-Offer-Language":checkoutContext?.language ?? offerLanguage, "X-Offer-Source":offerSource,"X-Offer-Currency":checkoutAvailable(checkoutContext)?"RUB":"USD"}:{}) },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: AbortSignal.timeout(["/operations", "/gifts"].includes(path) ? 25000 : 12000),
    });
    const value = await response.json();
    if (!response.ok) {
      const error = new Error("BILLING_REQUEST_FAILED");
      error.code = value.error?.code;
      error.status = response.status;
      throw error;
    }
    if (path === "/overview") globalThis.dispatchEvent?.(new Event("plv-account"));
    return value;
  }
  function screen(title, text) {
    clearTimeout(timer);
    clearTimeout(returnTimer);
    generation++;
    root.replaceChildren(el("h1", title));
    if (text) root.append(el("p", text, "portal-lead"));
    if (account && accountEmail)
      root.append(el("p", accountEmail, "portal-account"));
  }
  function returnToApp(automatic = false) {
    if (!androidReturn) return;
    const testing = location.hostname === "test.prettylisavpn.com";
    const scheme = testing ? "prettylisavpn-test" : "prettylisavpn";
    const app = testing ? "com.prettylisavpn.android.dev" : "com.prettylisavpn.android";
    const target = `intent://billing/return#Intent;scheme=${scheme};package=${app};end`;
    const link = el("a", t.returnAppButton, "button portal-return-app");
    link.href = target;
    link.dataset.returnApp = "";
    root.append(link);
    if (automatic) {
      root.append(el("p", t.returnAppCountdown, "portal-lead"));
      returnTimer = setTimeout(() => { location.assign(target); }, 5000);
    }
  }
  function checkoutError(message, operation = null) {
    checkoutOperation = null;
    screen(t.failure, message);
    history.replaceState(null, "", accountPath + "failure/" + (operation ? "?operation=" + operation.id : ""));
    // A UI timeout does not cancel an uncertain payment or discard its request UUID.
    root.append(button(t.check, () => {
      waitingSince = Date.now();
      return operation ? poll(operation.id) : load();
    }));
    returnToApp(true);
  }
  function availableRoutes(item, currency) {
    return (overview.payment_routes ?? []).filter(route => (item.originalOffer ?? campaign).routes.includes(route.id)
      && route.currencies.includes(currency)
      && (!item.recurring || (overview.new_contract_required && (route.recurring_currencies?.includes(currency) || intervalRoutes.includes(route.id))))
      && !(route.id === "SBP" && currency === "RUB" && item.total % 100 !== 0));
  }
  function packages(card, p) {
    let preview = false;
    const format = (amount, currency=p.currency, monthly=false) => new Intl.NumberFormat(offerLanguage, {
      style:"currency", currency, currencyDisplay:"narrowSymbol",
      minimumFractionDigits:monthly && currency==="USD"?1:currency==="RUB" && amount%100===0?0:2,
      maximumFractionDigits:monthly && currency==="USD"?1:2,
    }).format(amount/100);
    const duration = item => new Intl.NumberFormat(offerLanguage, {style:"unit",unit:item.unit??"month",unitDisplay:"long"}).format(item.months);
    const group = el("fieldset", null, "portal-packages");
    group.append(el("legend", "Premium"));
    const routePicker = el("select"), terms = el("p", "", "portal-price-note");
    const consent = el("label", null, "portal-consent"), check=el("input");
    check.type="checkbox";
    consent.append(check,document.createTextNode(repeatLabel));
    let current;
    const pay=button(t.pay,()=>{
      if (preview || !current || !selectedRoute || (current.recurring && !check.checked)) return;
      if (((current.originalOffer ?? campaign).confirm_payment || current.recurring) && !window.confirm((current.recurring?repeatLabel:t.pay)+" · "+format(current.total)+" / "+duration(current))) return;
      if (current.recurring) selection.recurring_months=current.term;
      return startPurchase();
    },true);
    const sync=()=>{pay.disabled=preview || !selectedRoute || (current.recurring && !check.checked);};
    check.addEventListener("change",sync);
    routePicker.addEventListener("change",()=>{selectedRoute=routePicker.value;sync();});
    const choose=item=>{
      current=item;
      selection={campaign:(item.originalOffer ?? campaign).campaign,package:item.package,months:item.months,total:item.total,code:item.code,...(offerSource?{source:offerSource}:{})};
      const routes=preview ? [] : availableRoutes(item,p.currency);
      routePicker.replaceChildren(...routes.map(route=>new Option(route.id==="SBP" && offerLanguage==="ru"?"СБП":route.id,route.id)));
      selectedRoute=routePicker.value;
      routePicker.hidden=routes.length<2 || item.total===0;
      check.checked=false;
      consent.hidden=!item.recurring;
      consent.style.display=item.recurring?"":"none";
      terms.textContent=!routes.length?t.paymentUnavailableTitle:item.recurring?repeatLabel+" · "+format(item.total)+" / "+duration(item):"";
      terms.hidden=!terms.textContent;
      pay.hidden=preview || !routes.length;
      pay.textContent=pay.hidden?"":t.pay+" · "+format(item.total);
      sync();
    };
    const items=[...campaign.packages];
    if (items.every(item=>item.term && !item.recurring)) items.sort((a,b)=>b.term-a.term);
    const preferred=items.find(item=>!item.originalOffer && item.package===campaign.chosen) ?? items.find(item=>item.recommended) ?? items[0];
    const rows = el("div",null,"package-rows");
    function renderRows() {
      rows.replaceChildren();
      for (const item of items) {
        const row=el("label"), radio=el("input");
        radio.type="radio";radio.name="package";radio.checked=item===(current??preferred);
        radio.addEventListener("change",()=>choose(item));
        const details=el("span");
        details.append(el("strong",[item.label,duration(item),item.recurring?repeatLabel:""].filter(Boolean).join(" · ")));
        if (!preview && campaign.applied && item.code === campaign.applied)
          details.append(el("small", {
            ru:"по промокоду",en:"promo applied",de:"mit aktionscode",
            fr:"code promo appliqué",es:"código aplicado","zh-CN":"已使用优惠码"
          }[offerLanguage] ?? "promo applied"));
        const price=preview?item.usd_preview:item;
        const show=value=>format(value,preview?"USD":p.currency);
        const total=preview?price.amount_minor:item.total;
        const original=price.original_amount_minor??price.price;
        if(total<original)details.append(el("del",show(original)));
        details.append(document.createTextNode(show(total)));
        row.append(radio,details);
        if(price.monthly_minor){
          const rate=el("b",format(price.monthly_minor,preview?"USD":p.currency,true));
          rate.append(el("small",offerLanguage==="ru"?"в месяц":t.monthly));
          row.append(rate);
        }
        rows.append(row);
      }
    }
    if(p.currency==="RUB" && items.every(item=>item.usd_preview)){
      const picker=el("div",null,"package-currency");
      for(const unit of ["RUB","USD"]){
        const toggle=el("button",unit);
        toggle.type="button";
        toggle.setAttribute("aria-pressed",String(unit==="RUB"));
        toggle.onclick=()=>{
          preview=unit==="USD";
          for(const other of picker.children)other.setAttribute("aria-pressed",String(other===toggle));
          renderRows();
          choose(current);
        };
        picker.append(toggle);
      }
      group.append(picker);
    }
    renderRows();
    group.append(rows);
    choose(preferred);
    card.append(group);
    card.append(routePicker,terms,consent,pay);
    const seen=campaign.campaign, code=campaign.applied??"";
    const observer=new IntersectionObserver(entries=>{
      if(!entries.some(entry=>entry.isIntersecting))return;
      observer.disconnect();
      void request("/offers",{seen,code,currency:p.currency,...offerContext()}).catch(()=>{});
    });
    observer.observe(group);
    return card;
  }
  function purchaseCard({ signedIn = false, stale = false, compact = false } = {}) {
    const p = purchasePresentation(
      purchaseOverview(),
      currency,
      savedPrices(),
      stale,
      checkoutContext,
    );
    const card = el("section", null, "portal-offer portal-purchase" + (compact ? " portal-purchase-compact" : ""));
    card.dataset.purchaseOffer = "";
    selection = null;
    if (signedIn && campaign && !stale && (campaignPayable(p) ||
      (p.currency==="USD" && !overview.auto_renew && campaign.packages.length &&
       campaign.packages.every(item=>item.monthly_minor && !item.recurring && !availableRoutes(item,"USD").length)))) return packages(card, p);
    if (p.reference) card.dataset.referencePrices = "";
    if (!compact) card.append(
      el(
        "p",
        p.contract ? t.fixedPrice : p.recurring ? t.selected : t.monthAccess,
        "portal-product-label",
      ),
      el("h2", "premium ⭐"),
      el("p", t.productSummary),
    );
    const features = el("ul", null, "portal-benefits");
    for (const feature of [t.unlimited, t.premiumServers, t.devices, t.traffic])
      features.append(el("li", feature));
    if (!compact) card.append(features);
    const row = el("div", null, "portal-price-row"),
      price = el("div");
    const amount = el("p", null, "portal-price");
    if (p.original)
      amount.append(
        el(
          "s",
          formatMonthlyPrice(
            p.original,
            p.currency,
            document.documentElement.lang,
          ),
        ),
      );
    amount.append(
      el(
        "strong",
        formatMonthlyPrice(p.amount, p.currency, document.documentElement.lang),
      ),
    );
    price.append(amount, el("p", t.monthly, "portal-price-period"));
    row.append(price);
    card.append(row);
    if (signedIn) {
      const pay = button(compact ? (p.action === "RENEW" ? t.renew : t.buy) : t.pay, () => startPurchase(), true);
      pay.disabled = true;
      if (p.canPay && !p.recurring) {
        pay.disabled = false;
      } else if (p.canPay) {
        const label = el("label", null, "portal-consent"),
          check = el("input");
        check.type = "checkbox";
        label.append(check, document.createTextNode(t.consent));
        check.addEventListener("change", () => {
          pay.disabled = !check.checked;
        });
        card.append(el("p", t.recurringTerms, "portal-price-note"), label);
      } else {
        const notice = el("p", t.paymentUnavailableTitle, "portal-price-note");
        notice.dataset.paymentUnavailable = "";
        card.append(notice);
      }
      card.append(pay);
    }
    return card;
  }
  function login() {
    account = accountEmail = overview = null;
    setHeaderSession(false);
    screen(t.signIn, giftOffer ? root.dataset.giftNote : t.signInText);
    const form = el("form"),
      emailLabel = el("label", t.email),
      email = el("input");
    email.type = "email";
    email.autocomplete = "email";
    email.required = true;
    email.maxLength = 320;
    emailLabel.append(email);
    form.append(emailLabel);
    const codeLabel = el("label", t.code),
      code = el("input");
    code.type = "text";
    code.inputMode = "numeric";
    code.autocomplete = "one-time-code";
    code.pattern = "[0-9]{6}";
    code.maxLength = 6;
    codeLabel.append(code);
    codeLabel.hidden = true;
    form.append(codeLabel);
    const submit = el("button", t.sendCode, "button");
    submit.type = "submit";
    form.append(submit);
    let sent = false;
    form.addEventListener("submit", (event) => {
      event.preventDefault();
      void guard(async () => {
        if (!sent) {
          await request("/request-otp", { email: email.value });
          sent = true;
          email.readOnly = true;
          code.required = true;
          codeLabel.hidden = false;
          submit.textContent = t.signIn;
          code.focus();
          form.append(
            el("p", t.codeSent),
            button(t.otherEmail, () => login()),
          );
        } else {
          await request("/login", { email: email.value, code: code.value });
          code.value = "";
          await load(true);
        }
      });
    });
    const layout = el("div", null, "portal-login-layout");
    if (giftOffer) {
      const [label, , [price]] = giftOffer;
      form.prepend(el("strong", label + " · " + price + " ₽"));
      layout.classList.add("gift-login");
    } else layout.append(purchaseCard());
    layout.append(form);
    root.append(layout);
  }
  const journalKey = () => "prettylisa.billing." + account;
  const rejectedPurchase = error => error.status === 409 && [
    "BILLING_OFFER_UNAVAILABLE", "BILLING_REVISION_CHANGED", "BILLING_ACTION_UNAVAILABLE",
    "BILLING_ROUTE_UNAVAILABLE", "BILLING_PRICE_UNSUPPORTED",
    "BILLING_REGION_UNAVAILABLE", "BILLING_REPLACEMENT_UNAVAILABLE",
    "BILLING_OPERATION_IN_PROGRESS",
  ].includes(error.code);
  const purchaseOverview = () => overview?.replacement_action
    ? { ...overview, actions: [overview.replacement_action] } : overview;
  function campaignPayable(p) {
    return !!p.offer?.id && !!overview.revision && overview.provider_mode==="LIVE" && overview.payment_operations_available
      && purchaseOverview().actions?.includes(p.action) && !overview.auto_renew
      && campaign?.packages.some(item=>availableRoutes(item,p.currency).length>0 || item.total%100!==0 && (item.originalOffer ?? campaign).routes.includes("SBP") && p.currency==="RUB");
  }
  async function startPurchase(journal = null) {
    clearTimeout(timer);
    generation++;
    checkoutOperation = null;
    journal ??= JSON.parse(localStorage.getItem(journalKey()) ?? "null");
    // Recover an uncertain POST using its exact UUID before replacing an unpaid
    // receipt. Never navigate to the recovered checkout on a fresh pay action.
    if (journal?.command && !journal.operation_id) {
      try {
        const recovered = await request("/operations", journal.command);
        localStorage.setItem(journalKey(), JSON.stringify({ operation_id: recovered.id }));
        if (recovered.status === "SUCCEEDED" && journal.command.action !== "CANCEL")
          return watch(recovered);
      } catch (error) {
        if (!rejectedPurchase(error)) throw error;
        localStorage.removeItem(journalKey());
      }
    }
    const value = await request("/overview");
    if (value.account_id !== account) return load();
    overview = value.billing;
    checkoutContext = await browserCheckoutContext();
    const p = purchasePresentation(purchaseOverview(), currency, savedPrices(), false, checkoutContext);
    if (selection) {
      if (!campaignPayable(p) || campaign.revision!==overview.revision || !selectedRoute) return load();
      return begin(p.action,p.offer.id,selectedRoute,overview.pending_operation_id);
    }
    if (!checkoutAvailable(checkoutContext)) return summary();
    if (!p.canPay) return checkoutError(t.paymentUnavailableTitle);
    if (value.commerce && campaignPayable(p)) return load();
    return begin(p.action, p.offer.id, "SBP", overview.pending_operation_id);
  }
  function sandboxCheckout() {
    const offer = overview.offers?.[0];
    const action = ["SUBSCRIBE", "RENEW"].find(name => overview.actions.includes(name));
    const pending = overview.pending_operation_id;
    screen("Sandbox · Тестовая оплата", "Деньги не списываются. Подтверждение выполняет оператор стенда.");
    if (pending) {
      root.append(el("p", "Ожидается подтверждение тестовой операции."));
    } else if (action && offer?.prices?.RUB?.amount_minor) {
      const command = {
        action, offer_id: offer.id, currency: "RUB", payment_route: "MIR",
        request_id: crypto.randomUUID(), expected_revision: overview.revision,
      };
      const pay = button("Тестовая оплата · " + offer.prices.RUB.amount_minor / 100 + " ₽", async () => {
        pay.disabled = true;
        try {
          const receipt = await request("/marketing/sandbox", command);
          if (!receipt.id || receipt.redirect_url) throw Error();
          window.dispatchEvent(new Event("plv-checkout"));
          await load();
        } finally { pay.disabled = false; }
      }, true);
      root.append(pay);
    }
    if (overview.paid_until) root.append(el("p", overview.plan + " · " + date(overview.paid_until)));
    root.append(button(t.refresh, () => load()), button(t.logout, logout));
  }
  async function load(afterLogin = false) {
    let value;
    const choice = nativeChoice;
    nativeChoice = null;
    checkoutContext = choice?.context ?? await browserCheckoutContext();
    try {
      value = await request("/overview");
    } catch (error) {
      if (error.code === "AUTH_INVALID") throw error;
      if (androidReturn) return checkoutError(t.error);
      screen(t.title, t.error);
      root.append(
        purchaseCard({ signedIn: true, stale: true }),
        button(t.refresh, load),
      );
      return;
    }
    account = value.account_id;
    if (/^(1|3|12|1200|[a-f0-9-]{36})$/.test(giftReturn ?? "")) {
      const gifts = accountPath.replace("/account/", "/gifts/");
      if (afterLogin === true && giftOffer && value.email && checkoutAvailable(checkoutContext) &&
          sessionStorage.getItem("gift-login:" + intent) === giftReturn) {
        sessionStorage.removeItem("gift-login:" + intent);
        const key = "gift-order:" + account;
        const [ , months, [price]] = giftOffer;
        if (!sessionStorage.getItem(key) && !sessionStorage.getItem(key + ":request")) {
          sessionStorage.setItem(key + ":request", intent);
          screen(t.preparing, t.preparingText);
          try {
            const result = await request("/gifts", {
              request_id: intent, months, recipient: value.email,
              amount_minor: price * 100, context: checkoutContext,
            });
            if (!/^[a-f0-9-]{36}$/.test(result.order_id)) throw new Error("INVALID_GIFT_ORDER");
            sessionStorage.setItem(key, result.order_id);
            sessionStorage.removeItem(key + ":request");
            if (result.state === "PENDING" && result.redirect)
              return location.replace(providerURL(result.redirect));
            return location.replace(gifts + "?order=" + result.order_id);
          } catch (error) {
            if ([409, 422].includes(error.status)) sessionStorage.removeItem(key + ":request");
            screen(t.failure, t.error);
            root.append(button(t.refresh, () => location.replace(gifts + "?term=" + months)));
            return;
          }
        }
      }
      const key = giftReturn.length === 36 ? "order" : "term";
      location.replace(gifts + "?" + key + "=" + giftReturn);
      return;
    }
    setHeaderSession(true, () => guard(logout));
    accountEmail = value.email;
    overview = value.billing;
    if (overview.provider_mode === "SANDBOX" &&
        ["http://127.0.0.1:18761", "https://test.prettylisavpn.com"].includes(location.origin)) {
      return sandboxCheckout();
    }
    try {
      if (androidEntry || (autoPay && autoPayClient === "android")) sessionStorage.setItem(returnKey, account);
      androidReturn = sessionStorage.getItem(returnKey) === account || /Android/i.test(navigator.userAgent);
    } catch { /* Return navigation never controls billing authorization. */ }
    intervalRoutes=value.package_recurring_routes??[];
    contractMonths=value.contract_months??1;
    baseCampaign = value.commerce;
    campaign = baseCampaign;
    selection = null;
    if (!choice && !overview.lifetime && !overview.auto_renew && (campaign?.manual || value.checkout_context?.promo)) {
      let linked;
      try {
        linked = JSON.parse(sessionStorage.getItem("prettylisa.promo") ?? "null");
        sessionStorage.removeItem("prettylisa.promo");
      } catch { /* Optional promotion link. */ }
      if(value.checkout_context?.promo) linked={code:value.checkout_context.promo,at:Date.now()};
      if (linked && /^[A-Z0-9_-]{3,32}$/.test(linked.code) && Date.now() >= linked.at && Date.now() - linked.at < 3600000) {
        const applied = await request("/offers",{code:linked.code,currency:checkoutAvailable(checkoutContext)?"RUB":"USD",...offerContext()});
        if (!applied && value.checkout_context?.promo) return checkoutError(invalidLabel);
        if (applied) campaign = withPromotion(baseCampaign, applied, linked.code);
      }
    }
    if (campaign) campaign.revision = overview.revision;
    const shouldStartPayment = autoPay && !campaign;
    autoPay = false;
    sessionStorage.removeItem(entryKey);
    let saved;
    try {
      saved = localStorage.getItem(journalKey());
    } catch {
      /* Reading the account does not require optional browser storage. */
    }
    let journal;
    if (saved) {
      try {
        journal = JSON.parse(saved);
      } catch {
        localStorage.removeItem(journalKey());
      }
      if (journal?.redirected && journal.operation_id)
        redirectedOperation = journal.operation_id;
    }
    if (returnedOperation)
      return watch(
        await request("/operations/" + encodeURIComponent(returnedOperation)),
      );
    if (choice) {
      // Only a fresh handoff can replace a verified unpaid one-time checkout.
      if (journal?.command && !journal.operation_id) return send(journal.command);
      if (overview.pending_operation_id && !overview.replacement_action)
        return watch(await request("/operations/" + encodeURIComponent(overview.pending_operation_id)));
      const p = purchasePresentation(purchaseOverview(), currency, savedPrices(), false, checkoutContext);
      const item = matchNativeCard(campaign, choice.id, p.currency);
      const routes = item ? availableRoutes(item, p.currency) : [];
      const route = routes.find(r => r.id === "SBP") ?? routes[0];
      if (!item || !route || !campaignPayable(p)) return checkoutError(t.paymentUnavailableTitle);
      if (campaign.confirm_payment && !window.confirm(t.pay + " · " +
          money({amount_minor:item.total, currency:p.currency}))) return summary();
      selection = { campaign:campaign.campaign, package:item.package, months:item.months,
        total:item.total, code:item.code };
      return begin(p.action, p.offer.id, route.id, overview.pending_operation_id);
    }
    if (shouldStartPayment && !checkoutAvailable(checkoutContext)) return summary();
    if (shouldStartPayment) {
      const p = purchasePresentation(purchaseOverview(), currency, savedPrices(), false, checkoutContext);
      if (!p.recurring) return startPurchase(journal);
    }
    // Refreshing an interrupted POST is still the same accepted payment intent.
    if (journal?.command && !journal.operation_id) return send(journal.command);
    const statusOnly = returning || purchasePresentation(overview, currency, null, false, checkoutContext).recurring;
    if (statusOnly && overview.pending_operation_id)
      return watch(
        await request(
          "/operations/" + encodeURIComponent(overview.pending_operation_id),
        ),
      );
    if (journal && typeof journal === "object") {
      if (statusOnly && journal.operation_id && !shouldStartPayment)
        return watch(
          await request(
            "/operations/" + encodeURIComponent(journal.operation_id),
          ),
        );
    }
    if (cancelRequested && overview.actions.includes("CANCEL")) {
      cancelRequested = false;
      return cancel();
    }
    cancelRequested = false;
    if (shouldStartPayment) {
      const purchase = purchasePresentation(overview, currency, savedPrices(), false, checkoutContext);
      // Existing recurring contracts still require their explicit consent screen.
      if (purchase.canPay && !purchase.recurring) return begin(purchase.action, purchase.offer.id, "SBP");
      if (!purchase.recurring) return checkoutError(t.paymentUnavailableTitle);
    }
    summary();
  }
  const codeLabels = ({
  "ru": [
    "промокод или сертификат",
    "применить",
    "активировать сертификат",
    "сертификат активирован",
    "код недоступен",
    "пожизненно ∞",
    "сначала отключите автопродление",
    "сначала завершите оплату"
  ],
  "en": [
    "promo or gift code",
    "apply",
    "activate gift",
    "gift activated",
    "code unavailable",
    "lifetime ∞",
    "turn off auto-renewal first",
    "complete the pending payment first"
  ],
  "de": [
    "aktions- oder geschenkcode",
    "anwenden",
    "gutschein aktivieren",
    "gutschein aktiviert",
    "code nicht verfügbar",
    "lebenslang ∞",
    "zuerst automatische verlängerung deaktivieren",
    "zuerst zahlung abschließen"
  ],
  "fr": [
    "code promo ou cadeau",
    "appliquer",
    "activer le cadeau",
    "cadeau activé",
    "code indisponible",
    "à vie ∞",
    "désactivez le renouvellement automatique",
    "terminez le paiement en cours"
  ],
  "es": [
    "código promocional o regalo",
    "aplicar",
    "activar regalo",
    "regalo activado",
    "código no disponible",
    "de por vida ∞",
    "desactiva la renovación automática",
    "completa el pago pendiente"
  ],
  "zh": [
    "优惠码或礼品码",
    "使用",
    "激活礼品",
    "已激活",
    "代码不可用",
    "终身 ∞",
    "请先关闭自动续订",
    "请先完成付款"
  ]
})[offerLanguage] ?? ["promo or gift code","apply","activate gift","gift activated","code unavailable","lifetime ∞","turn off auto-renewal first","complete the pending payment first"];
  function codeEntry() {
    const box = el("details", null, "portal-code");
    box.append(el("summary", codeLabels[0]));
    if (overview.auto_renew) {
      box.append(el("p",codeLabels[6]));
      return box;
    }
    const input=el("input");
    input.placeholder=codeLabels[0];
    input.setAttribute("aria-label",codeLabels[0]);
    input.maxLength=32;
    input.autocomplete="off";
    input.spellcheck=false;
    input.className="ym-disable-keys";
    input.value=campaign?.applied??"";
    const status=el("p");
    status.role="status";
    let confirmed="";
    const apply=button(codeLabels[1],async()=>{
      const code=input.value.trim().toUpperCase();
      if (!code) return;
      const redeem=confirmed===code;
      input.disabled=true;
      try {
        const reply=await request(redeem?"/codes/redeem":"/codes/preview",{code,...offerContext()});
        if(reply.kind==="promo" && !redeem){
          const next=reply.offer;
          campaign={...withPromotion(baseCampaign, next, code),revision:overview.revision};
          return summary();
        }
        if(reply.kind!=="gift") throw new Error();
        if(redeem){
          await load();
          root.prepend(el("p",codeLabels[3],"portal-badge"));
          return;
        }
        confirmed=code;
        status.textContent="premium · "+(reply.months===1200?codeLabels[5]:new Intl.NumberFormat(offerLanguage,{style:"unit",unit:"month",unitDisplay:"long"}).format(reply.months))+" · 0 ₽";
        apply.textContent=codeLabels[2];
        apply.classList.add("gift-activate");
      }catch(error){
        if(error.status!==409 && error.status!==422) throw error;
        if (error.code === "PROMO_EXPIRED") {
          status.textContent = ({
            ru:"срок промокода истёк", en:"promo code expired",
            de:"aktionscode abgelaufen", fr:"code promo expiré",
            es:"el código promocional ha caducado", "zh-CN":"优惠码已过期",
          })[offerLanguage] ?? "promo code expired";
        } else {
          status.textContent=error.code==="GIFT_PAYMENT_PENDING" ? codeLabels[7] : codeLabels[4];
        }
      }finally{input.disabled=false;}
    });
    input.addEventListener("input",()=>{
      confirmed="";
      apply.classList.remove("gift-activate");
      apply.textContent=codeLabels[1];
      status.textContent="";
    });
    box.append(input,status,apply);
    box.open=!!campaign?.applied;
    return box;
  }
  function summary() {
    const planLabel =
      `${overview.plan.toLowerCase()} ${planEmoji[overview.plan] ?? ""}`.trim();
    const showPurchase = !overview.lifetime && (
      !checkoutAvailable(checkoutContext) ||
      overview.new_contract_required ||
      overview.plan !== "PREMIUM" ||
      overview.replacement_action ||
      overview.actions.includes("RENEW"));
    screen(t.title, showPurchase ? null : t.fixedPrice);
    const card = el("section", null, "portal-plan");
    card.append(el("p", t.yourPlan), el("span", planLabel, "portal-badge"));
    if (overview.current_price && !showPurchase)
      card.append(el("h2", money(overview.current_price) + " / " + (contractMonths===1?t.month:new Intl.NumberFormat(offerLanguage,{style:"unit",unit:"month",unitDisplay:"long"}).format(contractMonths))));
    if (overview.lifetime) card.append(el("p",codeLabels[5]));
    else if (overview.paid_until) {
      card.append(el("p", t.paidUntil + " " + date(overview.paid_until)));
      card.append(el("p", t.daysLeft + ": " + Math.max(0, Math.ceil((Date.parse(overview.paid_until) - Date.now()) / 86400000)), "portal-days-left"));
    }
    if (overview.payment_method)
      card.append(
        el(
          "p",
          overview.payment_method.kind === "SBP"
            ? t.sbpAccount
            : overview.payment_method.label,
        ),
      );
    if (
      overview.auto_renew &&
      overview.next_charge_at &&
      overview.next_charge_price && checkoutAvailable(checkoutContext)
    )
      card.append(
        el(
          "p",
          t.next +
            " " +
            date(overview.next_charge_at) +
            " · " +
            money(overview.next_charge_price),
        ),
      );
    else if (
      !overview.auto_renew &&
      overview.paid_until &&
      !purchasePresentation(overview, currency, null).oneTime
    )
      card.append(el("p", t.noRenewal));
    const paid = ["PREMIUM", "PLATINUM"].includes(overview.plan) && overview.paid_until;
    if (showPurchase && paid) card.prepend(purchaseCard({ signedIn: true, compact: true }));
    if (showPurchase && !paid) root.append(purchaseCard({ signedIn: true }));
    root.append(card);
    if (!overview.lifetime && overview.plan!=="PLATINUM") {
      const purchase = root.querySelector(".portal-purchase");
      if (purchase) purchase.after(codeEntry());
      else card.append(codeEntry());
    }
    const live = overview.provider_mode === "LIVE" && overview.payment_operations_available;
    if (live && overview.actions.includes("CANCEL")) {
      const stop = button(t.cancelSubscription, cancel);
      stop.classList.add("portal-danger");
      card.append(stop);
    }
    root.append(
      button(t.refresh, load),
      button(t.logout, logout),
    );
  }
  async function logout() {
    await request("/logout", {});
    login();
  }
  function cancel() {
    screen(t.cancelSubscription, overview.auto_renew ? t.cancelText : t.stopReminders);
    if (overview.auto_renew) root.append(el("p", t.stopReminders));
    if (overview.paid_until) root.append(el("p", t.paidUntil + " " + date(overview.paid_until)));
    root.append(el("p", t.newPrice));
    root.append(
      button(t.keep, summary, true),
      button(t.cancelSubscription, () => begin("CANCEL", null, null)),
    );
  }
  async function begin(action, offer_id, payment_route, replaceOperation = null) {
    waitingSince = Date.now();
    redirectedOperation = null;
    checkoutOperation = null;
    returning = false;
    returnedOperation = null;
    history.replaceState(null, "", accountPath + "?currency=" + currency);
    const command = {
      action,
      offer_id,
      payment_route,
      currency: selection && action!=="CANCEL" && !checkoutAvailable(checkoutContext)?"USD":"RUB",
      request_id: crypto.randomUUID(),
      expected_revision: overview.revision,
      checkout_context: checkoutContext,
      ...(selection && action !== "CANCEL" ? {selection} : {}),
      ...(replaceOperation ? { replace_operation_id: replaceOperation } : {}),
    };
    localStorage.setItem(journalKey(), JSON.stringify({ command })); // Before POST; a lost response reuses this exact key.
    await send(command);
  }
  async function send(command) {
    try {
      const operation = await request("/operations", command);
      checkoutOperation = command.action === "CANCEL" ? null : operation.id;
      localStorage.setItem(
        journalKey(),
        JSON.stringify({ operation_id: operation.id }),
      );
      await watch(operation);
    } catch (error) {
      if (rejectedPurchase(error)) {
        localStorage.removeItem(journalKey());
        await load();
      }
      throw error;
    }
  }
  async function watch(operation) {
    if (operation.status !== "PENDING") {
      try {
        localStorage.removeItem(journalKey());
      } catch {
        /* A verified return result remains readable when storage is disabled. */
      }
      const value = await request("/overview");
      overview = value.billing;
      const success = operation.status === "SUCCEEDED";
      history.replaceState(
        null,
        "",
        accountPath +
          (success ? "success/" : "failure/") +
          "?operation=" +
          operation.id,
      );
      screen(
        success ? t.success : t.failure,
        success ? t.successText : t.failureText,
      );
      if (overview.paid_until)
        root.append(el("p", t.paidUntil + " " + date(overview.paid_until)));
      returnedOperation = operation.id;
      returning = true;
      root.append(
        button(
          success ? t.manage : t.retry,
          async () => {
            returnedOperation = null;
            returning = false;
            history.replaceState(
              null,
              "",
              accountPath + "?currency=" + currency,
            );
            await load();
          },
          true,
        ),
      );
      root.append(el("p", t.returnApp));
      returnToApp(true);
      const home = el("a", t.home, "portal-secondary");
      home.href = languagePrefix ? "/" + languagePrefix + "/" : "/";
      root.append(home);
      return;
    }
    if (
      !returning &&
      checkoutOperation === operation.id &&
      operation.redirect_url &&
      redirectedOperation !== operation.id
    ) {
      const destination = providerURL(operation.redirect_url);
      localStorage.setItem(
        journalKey(),
        JSON.stringify({ operation_id: operation.id, redirected: true }),
      );
      redirectedOperation = operation.id;
      location.assign(destination);
      return;
    }
    const visitedProvider = returning || redirectedOperation === operation.id;
    // Canceling an existing recurring agreement requires no checkout navigation.
    const awaitingConfirmation = visitedProvider || overview.auto_renew;
    if (Date.now() - waitingSince >= (awaitingConfirmation ? 90000 : 30000)) {
      return checkoutError(awaitingConfirmation ? t.pendingError : t.checkoutLinkError, operation);
    }
    screen(
      awaitingConfirmation ? t.pending : t.preparing,
      awaitingConfirmation ? t.pendingText : t.preparingText,
    );
    if (checkoutAvailable(checkoutContext) && !overview.auto_renew)
      root.append(button(t.pay, () => startPurchase(), true));
    root.append(button(t.check, () => poll(operation.id)));
    returnToApp();
    const current = generation;
    timer = setTimeout(() => {
      if (current === generation && !document.hidden && !locked)
        void poll(operation.id);
      else if (current === generation) void watch(operation);
    }, 3000);
  }
  async function poll(id) {
    const current = generation;
    try {
      const operation = await request("/operations/" + encodeURIComponent(id));
      if (current === generation) await watch(operation);
    } catch (error) {
      if (current !== generation) return;
      if (error.code === "AUTH_INVALID") login();
      else if (androidReturn) checkoutError(t.pendingError, { id });
      else {
        notify(t.pendingError);
        timer = setTimeout(() => void poll(id), 6000);
      }
    }
  }
  async function renewalFlow(journal) {
    const save = () =>
      sessionStorage.setItem("prettylisa.renewal", JSON.stringify(journal));
    let checkoutRequested = false;
    const submit = () => request("/renewals/pay", {
      token: journal.token, request_id: journal.request_id,
    });
    const pay = async () => {
      clearTimeout(timer);
      generation++;
      if (journal.request_pending) {
        const recovered = await submit();
        journal.request_pending = false;
        journal.operation_id = recovered.id;
        save();
        if (recovered.status === "SUCCEEDED") return show();
      }
      journal.request_id = crypto.randomUUID();
      journal.request_pending = true;
      journal.redirected = false;
      returning = false;
      save();
      const result = await submit();
      journal.request_pending = false;
      journal.operation_id = result.id;
      checkoutRequested = true;
      save();
      await show(result);
    };
    const show = async (submitted = null) => {
      const current = generation;
      const value = await request("/renewals/resolve", {
        token: journal.token,
      });
      if (current !== generation) return;
      const operation = submitted ?? (checkoutRequested && !journal.redirected ? await submit() : value.operation);
      if (current !== generation) return;
      if (operation?.status === "SUCCEEDED") {
        screen(t.success, t.successText);
        root.append(el("p", t.returnApp));
        returnToApp(true);
        sessionStorage.removeItem("prettylisa.renewal");
        return;
      }
      if (operation?.status === "PENDING") {
        journal.operation_id = operation.id;
        save();
        if (checkoutRequested && operation.redirect_url && !journal.redirected && !returning) {
          journal.redirected = true;
          save();
          location.assign(providerURL(operation.redirect_url));
          return;
        }
        const visitedProvider = returning || journal.redirected;
        screen(
          visitedProvider ? t.pending : t.preparing,
          visitedProvider ? t.pendingText : t.preparingText,
        );
        if (value.available) root.append(button(t.pay, pay, true));
        root.append(button(t.check, show));
        timer = setTimeout(() => {
          if (!document.hidden && !locked) void guard(show);
        }, 4000);
        return;
      }
      screen(t.monthAccess, value.available ? null : t.paymentUnavailableTitle);
      root.append(
        el("h2", money(value)),
        el("p", t.paidUntil + " " + date(value.paid_until)),
      );
      if (value.available)
        root.append(
          button(
            t.pay,
            pay,
            true,
          ),
        );
    };
    save();
    await show();
  }
  const fragment = new URLSearchParams(location.hash.slice(1));
  const entryLanguage = fragment.get("language");
  if (["ru", "en", "de", "fr", "es", "zh"].includes(entryLanguage)) {
    if (entryLanguage !== document.documentElement.lang.split("-")[0]) {
      location.replace(
        (entryLanguage === "ru" ? "" : "/" + entryLanguage) + "/account/",
      );
      return;
    }
  }
  const handoff = fragment.get("handoff");
  const renewal = fragment.get("renewal");
  let renewalJournal;
  try {
    renewalJournal = JSON.parse(
      sessionStorage.getItem("prettylisa.renewal") ?? "null",
    );
  } catch {
    /* Optional recovery. */
  }
  if (renewal && /^[A-Za-z0-9_-]{43}$/.test(renewal)) {
    if (renewalJournal?.token !== renewal)
      renewalJournal = { token: renewal, request_id: crypto.randomUUID() };
  } else if (!(
    new URLSearchParams(location.search).get("renewal") === "1" ||
    (returnedOperation && returnedOperation === renewalJournal?.operation_id)
  ))
    renewalJournal = null;
  if (renewalJournal) {
    history.replaceState(null, "", accountPath + "?renewal=1");
    await guard(() => renewalFlow(renewalJournal));
    return;
  }
  history.replaceState(null, "", pagePath());
  await guard(async () => {
    if (handoff) {
      const exchanged = await request("/exchange", { token: handoff });
      if (exchanged.checkout_context) {
        const language = exchanged.checkout_context.language.split("-")[0];
        const chosen = ["ru", "en", "de", "fr", "es", "zh"].includes(language)
          ? language
          : "en";
        if (exchanged.checkout_context.promo) autoPay=false;
        if (exchanged.checkout_context.card) {
          autoPay = false;
          offerSource = "";
          nativeChoice = {id: exchanged.checkout_context.card, context: {
            language: chosen, initial_country: exchanged.checkout_context.initial_country ?? null
          }};
        } else if (chosen !== document.documentElement.lang.split("-")[0]) {
          location.replace((chosen === "ru" ? "" : "/" + chosen) + "/account/" + (cancelRequested ? "?action=cancel" : "") + (androidEntry && !directEntry ? "#client=android" : ""));
          return;
        }
      }
    }
    await load();
  });
}
