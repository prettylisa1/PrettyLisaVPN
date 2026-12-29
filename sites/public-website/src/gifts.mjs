import { browserCheckoutContext, checkoutAvailable } from "./pricing.mjs";

const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
export async function mountGifts(form, session) {
  const t = JSON.parse(form.dataset.gifts);
  const scope = form.closest("article");
  const button = form.querySelector("button");
  const email = form.querySelector("input");
  const notice = form.querySelector("[role=status]");
  const query = new URLSearchParams(location.search);
  const terms = [...scope.querySelectorAll("[name=term]")];
  const selected = () => terms.find(input => input.checked);
  for (const input of terms) if (input.value === query.get("term")) input.checked = true;
  const [account, context] = await Promise.all([session, browserCheckoutContext()]);
  const key = "gift-order:" + account;
  let order = query.get("order") || sessionStorage.getItem(key);
  if (!uuid.test(order)) order = null;
  let timer, polls = 0, busy = false, action;
  function show(label, message, handler) {
    notice.textContent = message;
    button.textContent = label;
    button.hidden = !label;
    button.disabled = !handler;
    action = handler;
  }
  function login() {
    const target = location.pathname.replace("/gifts/", "/account/") + "?gift=";
    if (order) return location.assign(target + order);
    const intent = crypto.randomUUID();
    sessionStorage.setItem("gift-login:" + intent, selected().value);
    location.assign(target + selected().value + "#intent=" + intent);
  }
  function choose() {
    if (busy || order) return;
    const usd = scope.querySelector("[value=USD]").checked;
    const allowed = !usd && checkoutAvailable(context);
    email.parentElement.hidden = !allowed || !account;
    email.disabled = email.parentElement.hidden;
    if (!allowed) return show("", usd ? t.usd : t.unavailable);
    if (!account) return show(t.login, "", login);
    show(t.pay + " · " + selected().dataset.minor / 100 + " ₽", "", pay);
  }
  function pay() {
    const term = selected();
    const id = sessionStorage.getItem(key + ":request") || crypto.randomUUID();
    sessionStorage.setItem(key + ":request", id);
    return request({request_id:id, months:Number(term.value), recipient:email.value.trim(),
      amount_minor:Number(term.dataset.minor), context});
  }
  function reset() {
    sessionStorage.removeItem(key);
    location.replace(location.pathname);
  }
  async function request(body) {
    clearTimeout(timer);
    busy = true;
    button.disabled = true;
    for (const input of scope.querySelectorAll("input")) input.disabled = true;
    try {
      if (body) globalThis.dispatchEvent?.(new Event("plv-gift-checkout"));
      const response = await fetch("/api/web/billing/gifts" + (body ? "" : "/" + order), {
        method: body ? "POST" : "GET", credentials:"same-origin", cache:"no-store",
        redirect:"error", signal:AbortSignal.timeout(25000),
        headers:{"Content-Type":"application/json","X-PrettyLisa-Web":"1"},
        body:body ? JSON.stringify(body) : undefined,
      });
      if (response.status === 401) return show(t.login, "", login);
      if (response.status === 404 && order) return show(t.again,t.error,reset);
      if ([409,422].includes(response.status) && body) {
        sessionStorage.removeItem(key + ":request");
        for (const input of scope.querySelectorAll("input")) input.disabled = false;
        busy = false;
        choose();
        notice.textContent = t.error;
        return;
      }
      if (!response.ok) throw new Error();
      const value = await response.json();
      if (!uuid.test(value.order_id) || (order && order !== value.order_id)) throw new Error();
      order = value.order_id;
      for (const term of terms) {
        term.checked = Number(term.value) === value.months;
        term.closest("label").hidden = !term.checked;
      }
      scope.querySelector(".gift-currency").hidden = true;
      scope.querySelector("[value=RUB]").checked = true;
      email.parentElement.hidden = true;
      sessionStorage.setItem(key, order);
      sessionStorage.removeItem(key + ":request");
      if (["CANCELED","SENT","REVIEW"].includes(value.state)) {
        sessionStorage.removeItem(key);
        return show(t.again,t[value.state.toLowerCase()],reset);
      }
      const redirect = value.state === "PENDING" && value.redirect && new URL(value.redirect);
      const resume = redirect?.protocol === "https:" ? () => location.assign(redirect.href) : null;
      if (body && resume) return resume();
      show(resume ? t.resume : t.check, value.state === "PAID" ? t.paid : t.pending, resume || (() => request()));
      if (++polls < 90) timer = setTimeout(() => request(), 4000);
    } catch {
      show(t.check,t.error,() => request(body));
    }
  }
  form.addEventListener("submit", event => {
    event.preventDefault();
    if (!button.disabled) action?.();
  });
  scope.addEventListener("change", choose);
  if (!order) choose();
  else if (!account) show(t.login,"",login);
  else await request();
}
