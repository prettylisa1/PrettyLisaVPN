import { useState } from "react";
import "./packages.css";

export const labels: Record<string, string[]> = {
  ru: [
    "Промокод или сертификат",
    "Применить",
    "Активировать сертификат",
    "Сертификат активирован",
    "Код недоступен",
    "Пожизненно ∞",
    "Сначала отключите автопродление",
    "Сначала завершите оплату",
  ],
  en: [
    "Promo or gift code",
    "Apply",
    "Activate gift",
    "Gift activated",
    "Code unavailable",
    "Lifetime ∞",
    "Turn off auto-renewal first",
    "Complete the pending payment first",
  ],
  de: [
    "Aktions- oder Geschenkcode",
    "Anwenden",
    "Gutschein aktivieren",
    "Gutschein aktiviert",
    "Code nicht verfügbar",
    "Lebenslang ∞",
    "Zuerst automatische Verlängerung deaktivieren",
    "Zuerst Zahlung abschließen",
  ],
  fr: [
    "Code promo ou cadeau",
    "Appliquer",
    "Activer le cadeau",
    "Cadeau activé",
    "Code indisponible",
    "À vie ∞",
    "Désactivez le renouvellement automatique",
    "Terminez le paiement en cours",
  ],
  es: [
    "Código promocional o regalo",
    "Aplicar",
    "Activar regalo",
    "Regalo activado",
    "Código no disponible",
    "De por vida ∞",
    "Desactiva la renovación automática",
    "Completa el pago pendiente",
  ],
  zh: [
    "优惠码或礼品码",
    "使用",
    "激活礼品",
    "已激活",
    "代码不可用",
    "终身 ∞",
    "请先关闭自动续订",
    "请先完成付款",
  ],
};
export type Reply =
  { kind: "gift"; months: number; paid_until: string } | { kind: "promo" };
export function CodeEntry({
  language,
  run,
  blocked,
}: {
  language: string;
  run: (code: string, redeem: boolean) => Promise<Reply>;
  blocked?: "renew" | "pending";
}) {
  const [code, setCode] = useState(""),
    [busy, setBusy] = useState(false),
    [note, setNote] = useState("");
  const [gift, setGift] = useState<Extract<Reply, { kind: "gift" }>>();
  const t = labels[language] ?? labels.en;
  async function apply() {
    if (busy) return;
    setBusy(true);
    setNote("");
    try {
      const reply = await run(code.trim().toUpperCase(), !!gift);
      if (reply.kind === "gift") {
        if (gift) {
          setNote(
            t[3] +
              " · " +
              (reply.months === 1200
                ? t[5]
                : new Date(reply.paid_until).toLocaleDateString(language)),
          );
          setGift(undefined);
          setCode("");
        } else setGift(reply);
      }
    } catch {
      setNote(t[4]);
    } finally {
      setBusy(false);
    }
  }
  return (
    <details className="gift-entry">
      <summary>
        <svg
          aria-hidden="true"
          width="18"
          height="18"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          strokeWidth="1.7"
        >
          <path d="M3 8h18v4H3zM5 12v9h14v-9M12 8v13M12 8C1 8 6 -4 12 8C18 -4 23 8 12 8Z" />
        </svg>{" "}
        {t[0]}
      </summary>
      {blocked ? (
        <p>{t[blocked === "renew" ? 6 : 7]}</p>
      ) : (
        <>
          <input
            aria-label={t[0]}
            placeholder={t[0]}
            autoComplete="off"
            spellCheck={false}
            disabled={busy}
            maxLength={32}
            value={code}
            onChange={(e) => {
              setGift(undefined);
              setNote("");
              setCode(e.target.value);
            }}
          />
          {gift && (
            <p>
              Premium ·{" "}
              {gift.months === 1200
                ? t[5]
                : new Intl.NumberFormat(language, {
                    style: "unit",
                    unit: "month",
                    unitDisplay: "long",
                  }).format(gift.months)}{" "}
              · 0 ₽
            </p>
          )}
          <button
            type="button"
            disabled={busy || !code.trim()}
            onClick={() => void apply()}
          >
            {gift ? t[2] : t[1]}
          </button>
        </>
      )}
      <span role="status">{note}</span>
    </details>
  );
}
