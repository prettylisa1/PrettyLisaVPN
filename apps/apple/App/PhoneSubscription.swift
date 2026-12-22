#if os(iOS)
import SwiftUI
import PrettyLisaCore

struct PhoneSubscription: View {
    @ObservedObject var model: AppModel
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale

    private var context: CheckoutContext { .current }
    private var plan: String { model.billing?.plan ?? model.profile?.plan ?? "FREE" }
    private var disabled: Bool { model.fixtures || model.busy || model.billing?.pending_operation_id != nil }
    private var renew: Bool { plan == "PREMIUM" && model.billing?.new_contract_required != true }
    private var packages: [NativeCard] {
        let all = model.billing?.cards ?? []
        let local = all.filter { $0.currency == context.currency }
        let visible = local.isEmpty && context.currency == "USD" ? all.filter { $0.usd_preview != nil } : local
        return visible.sorted { ($0.term ?? 0) > ($1.term ?? 0) }
    }
    private func portal(cancel: Bool = false, card: String? = nil) {
        model.openBillingPortal(cancel: cancel, card: card) { url in openURL(url) }
    }
    private func amount(_ minor: Int64, _ currency: String) -> String {
        (Decimal(minor) / 100).formatted(.currency(code: currency).locale(locale)
            .precision(.fractionLength(minor % 100 == 0 ? 0 : 2)))
    }

    var body: some View {
        PhonePage(title: L("ui_subscription")) {
            if model.waitingForPage {
                PhonePageLoader()
            } else if model.pageLoad.failed || model.billing == nil {
                PhoneLoadFailure(model: model)
            } else {
                subscriptionContent
            }
        }.refreshable { await model.loadPage() }
    }

    @ViewBuilder private var subscriptionContent: some View {
        if !packages.isEmpty {
            PackagePicker(cards: packages, context: context, renew: renew, paymentDisabled: disabled) {
                portal(card: $0)
            }.disabled(model.busy)
        }
        if let billing = model.billing, let paid = billing.paid_until,
           ["PREMIUM", "PLATINUM"].contains(plan), billing.status != "EXPIRED" {
            if packages.isEmpty && billing.lifetime != true { purchase }
            GiftEntry(model: model, billing: billing)
            access(billing, paid: paid)
        } else {
            if packages.isEmpty { premium }
            if let billing = model.billing { GiftEntry(model: model, billing: billing) }
            Text(L("ui_your_plan") + " · " + PhonePlan.label(plan))
                .font(PhoneStyle.font(14, .medium)).foregroundStyle(PhoneStyle.card)
        }
        if plan != "PREMIUM" {
            tier(demo: false)
            tier(demo: true)
        }
        if let billing = model.billing {
            if billing.payment_method != nil || billing.auto_renew { payment(billing) }
            if billing.pending_operation_id != nil {
                Button(L("billing_portal")) { portal() }.buttonStyle(PhoneActionStyle())
                    .disabled(model.busy || model.fixtures)
            }
        }
    }

    private var purchase: some View {
        Button(L(renew ? "subscription_renew" : "subscription_buy")) { portal() }
            .buttonStyle(PhoneActionStyle()).disabled(disabled)
    }

    private var premium: some View {
        let currency = context.currency
        let price = model.billing?.offers.first?.prices[currency]
        return VStack(alignment: .leading, spacing: 16) {
            Text(PhonePlan.label("PREMIUM")).font(PhoneStyle.font(22, .bold))
            Text(L("plan_unlimited")).foregroundStyle(PhoneStyle.mint).font(PhoneStyle.font(17, .semibold))
            if let price {
                if let original = price.original_amount_minor, original > price.amount_minor {
                    Text(amount(original, currency)).strikethrough().opacity(0.75)
                }
                Text(amount(price.amount_minor, currency)).font(PhoneStyle.font(44, .bold))
                    .lineLimit(1).minimumScaleFactor(0.65)
                Text(L("subscription_per_month")).font(PhoneStyle.font(14))
            } else {
                Text(L("billing_reference_month")).font(PhoneStyle.font(20, .bold))
                Text(L("billing_reference_prices")).font(PhoneStyle.font(13))
            }
            highlights(["plan_all_countries", "plan_split", "plan_five_devices"])
            purchase
        }.foregroundStyle(PhoneStyle.card).padding(22).frame(maxWidth: .infinity, alignment: .leading)
            .background(PhoneStyle.chrome, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(PhoneStyle.lilac.opacity(0.55)))
    }

    private func tier(demo: Bool) -> some View {
        let current = !demo && plan == "FREE"
        return PhoneCard {
            if current {
                Text(L("plan_current")).font(PhoneStyle.font(13, .bold))
                    .padding(8).background(PhoneStyle.mint, in: Capsule())
            }
            Text(demo ? "DEMO · Android / Windows" : PhonePlan.label("FREE")).font(PhoneStyle.font(20, .bold))
            Text(L(demo ? "plan_quarter_hour" : "plan_hour")).font(PhoneStyle.font(17, .semibold))
            highlights(demo ? ["plan_auto_only", "plan_all_traffic_only", "plan_device_only"]
                            : ["plan_free_countries", "plan_split", "plan_five_devices"])
        }.overlay(RoundedRectangle(cornerRadius: 18).stroke(current ? PhoneStyle.mint : .clear, lineWidth: 2))
    }

    private func highlights(_ keys: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(keys, id: \.self) { key in
                Label(L(key), systemImage: "checkmark.circle").font(PhoneStyle.font(15))
            }
        }
    }

    private func access(_ billing: BillingOverview, paid: String) -> some View {
        PhoneCard {
            Text(PhonePlan.label(plan)).font(PhoneStyle.font(18, .bold))
            if plan == "PLATINUM" { Text(L("subscription_platinum")) }
            if billing.lifetime == true { Text(GiftEntry.labels[5]) } else { detail("subscription_active_until", formatDate(paid)) }
            if billing.lifetime != true, let date = WireJSON.date(paid) {
                TimelineView(.periodic(from: .now, by: 60)) { tick in
                    HStack {
                        Text(L("subscription_days_left_label"))
                        Text(String(max(0, Int(ceil(date.timeIntervalSince(tick.date) / 86400)))))
                    }.font(PhoneStyle.font(15, .semibold)).foregroundStyle(PhoneStyle.chrome)
                }
            }
            if billing.lifetime != true, billing.new_contract_required != true, let price = billing.current_price, let code = price.currency {
                detail("apple_contract_price", amount(price.amount_minor, code))
            } else if let price = billing.offers.first?.prices[context.currency] {
                detail("subscription_per_month", amount(price.amount_minor, context.currency))
                Text(L("billing_resubscribe")).font(PhoneStyle.font(13))
            }
            if billing.provider_mode == "LIVE", billing.payment_operations_available == true, billing.actions.contains("CANCEL") {
                Button(L("subscription_cancel"), role: .destructive) { portal(cancel: true) }
                    .buttonStyle(.bordered).tint(PhoneStyle.danger).disabled(disabled)
            }
        }
    }

    private func detail(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L(key)).font(PhoneStyle.font(13)).foregroundStyle(PhoneStyle.secondary)
            Text(value).font(PhoneStyle.font(17, .semibold))
        }
    }

    private func payment(_ billing: BillingOverview) -> some View {
        PhoneCard {
            Text(L("subscription_payment_details")).font(PhoneStyle.font(20, .bold))
            detail("subscription_auto_renew", L(billing.auto_renew ? "ui_on" : "ui_off"))
            detail("subscription_payment_method", billing.payment_method?.kind == "SBP"
                   ? L("billing_sbp_account") : billing.payment_method?.summary ?? L("ui_none"))
            if let next = billing.next_charge_at, let price = billing.next_charge_price, let code = price.currency {
                Divider()
                detail("subscription_next_charge", formatDate(next))
                Text(amount(price.amount_minor, code)).font(PhoneStyle.font(24, .bold)).foregroundStyle(PhoneStyle.chrome)
            }
        }
    }
}
#endif
