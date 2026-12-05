import SwiftUI
import StewCore

/// Settings ▸ Account: sign in with an email address, see the plan, subscribe, manage
/// billing, sign out or delete the account. Once after sign-in it asks where the user
/// heard about stew.
struct AccountSettingsTab: View {
    @ObservedObject var account: AccountModel
    @State private var deleting = false
    /// The checkout the user picked; nil picks the first offer the server lists.
    @State private var chosenOffer: URL?

    var body: some View {
        WindowPage(title: SettingsTab.account.title) {
            FormStack {
                if account.signedIn {
                    signedIn
                } else if let start = account.signIn.pending {
                    waiting(start)
                } else {
                    signInForm
                }
            }
        }
        .confirmationDialog("Delete your stew account?", isPresented: $deleting) {
            Button("Delete account", role: .destructive) { account.deleteAccount() }
        } message: {
            Text(AccountDeletion.message(for: account.account))
        }
        .onAppear { account.paneOpened() }
    }

    private var problem: String? {
        account.signIn.problem?.message(host: account.host)
    }

    /// What stew Pro is, before there is an account to show.
    private var introCard: some View {
        HeroCard(
            symbol: Self.planSymbol, color: .blue, title: "stew Pro", status: nil, statusTone: nil,
            line: "Answer requests on your iPhone while you are away from the Mac. A new account starts with a free trial, no card needed. Everything else in stew is free."
        ) { EmptyView() }
    }

    static let planSymbol = "iphone.radiowaves.left.and.right"

    @ViewBuilder
    private var signInForm: some View {
        let sending = account.signIn.phase == .sending
        introCard
        if let notice = account.signedOutNotice {
            Notice(.error, notice)
        }
        VStack(alignment: .trailing, spacing: 10) {
            FormGroup(title: "Sign in") {
                FormRow(label: "Email", hint: "stew emails you a sign-in code and link.") {
                    TextField("Email", text: $account.signIn.email, prompt: Text(verbatim: "you@example.com"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.emailAddress)
                        .frame(width: 260)
                        .onSubmit { account.sendEmail() }
                        .disabled(sending)
                }
                if let problem {
                    FormCell { Notice(.error, problem) }
                }
            }
            FormButton(sending ? "Sending…" : "Send sign-in email", role: .primary) { account.sendEmail() }
                .disabled(!account.signIn.canSend)
        }
    }

    @ViewBuilder
    private func waiting(_ start: SignInStart) -> some View {
        let checking = account.signIn.isCheckingCode
        let wrongCode: Bool = {
            if case .wrongCode = account.signIn.problem { return true }
            return false
        }()
        introCard
        VStack(alignment: .leading, spacing: 10) {
            FormGroup(title: "Check your email") {
                FormRow(label: "Sent to") {
                    HStack(spacing: 10) {
                        Text(account.signIn.sentTo ?? account.signIn.trimmedEmail)
                            .font(TypeScale.body)
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        FormButton("Use another email") { account.useAnotherEmail() }
                    }
                }
                FormRow(label: "Code", hint: "Click the link in the email, or type the 6-digit code from it here.") {
                    DigitsField(digits: $account.code, mismatch: wrongCode, onSubmit: account.submitCode)
                        .onChange(of: account.code) { account.codeEdited() }
                        .disabled(checking || account.signIn.codesLocked)
                }
                if let problem {
                    FormCell { Notice(.error, problem) }
                }
            }
            HStack(spacing: 8) {
                AccountProgress(text: checking ? "Checking the code…" : "Waiting for you to click the link…")
                Spacer()
                FormButton("Sign in", role: .primary) { account.submitCode() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(account.code.count != 6 || checking || account.signIn.codesLocked)
            }
        }
    }

    @ViewBuilder
    private var signedIn: some View {
        if let details = account.account {
            let now = Date()
            let summary = AccountPlanSummary(plan: details.plan, appStore: details.appStore, nextPlan: details.nextPlan, now: now, dateText: DateText.ahead)
            let card = AccountPlanCard(plan: details.plan, appStore: details.appStore, nextPlan: details.nextPlan, now: now, dateText: DateText.ahead)
            if account.paymentOutcome == .paid {
                Notice(.success, summary.paidNotice)
            }
            if let problem = account.problem {
                Notice(.error, problem, action: ("Try again", { account.refresh() }))
            }
            planCard(card)
            if let webPlan = summary.webPlan {
                FormGroup(title: "Web plan") {
                    FormRow(label: webPlan.text, hint: webPlan.hint) { EmptyView() }
                }
            }
            subscribe(summary)
            if summary.hasBilling {
                FormGroup(title: "Billing") {
                    FormRow(label: "Subscription", hint: "Change the payment method, see invoices or cancel, on a Stripe page in your browser.") {
                        FormButton(account.busy == .billing ? "Opening…" : "Manage billing", external: true) { account.manageBilling() }
                            .disabled(account.busy != nil)
                    }
                }
            }
            accountGroup(details)
            if account.showsHeardFrom {
                heardFromQuestion
            }
        } else {
            // Signed in, and the first refresh has not come back yet.
            FormGroup(title: "Account") {
                FormCell { AccountProgress(text: "Loading your account…") }
                if let problem = account.problem {
                    FormCell { Notice(.error, problem, action: ("Try again", { account.refresh() })) }
                }
                FormRow(label: "Sign out") {
                    FormButton(account.busy == .signOut ? "Signing out…" : "Sign out") { account.signOut() }
                        .disabled(account.busy != nil)
                }
            }
        }
    }

    private func planCard(_ card: AccountPlanCard) -> some View {
        HeroCard(symbol: Self.planSymbol, color: .blue, title: card.title, status: card.status, statusTone: card.tone.pillTone, line: card.line) {
            if card.figure != nil || card.caption != nil {
                VStack(alignment: .trailing, spacing: 4) {
                    if let figure = card.figure {
                        Text(figure)
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(card.figureUrgent ? Tone.orange.color : Palette.text)
                    }
                    if let caption = card.caption {
                        Text(caption)
                            .font(TypeScale.caption)
                            .monospacedDigit()
                            .foregroundStyle(Palette.secondary)
                    }
                }
                .fixedSize()
            }
        }
    }

    /// The signed-in address with Sign out, and Delete account on a row of its own.
    private func accountGroup(_ details: Account) -> some View {
        FormGroup(title: "Account") {
            FormRow(label: "Email") {
                HStack(spacing: 10) {
                    Text(details.email)
                        .font(TypeScale.body)
                        .foregroundStyle(Palette.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(details.email)
                    FormButton(account.busy == .signOut ? "Signing out…" : "Sign out") { account.signOut() }
                        .disabled(account.busy != nil)
                }
            }
            FormRow(label: "Delete account", hint: details.appStoreRenews
                ? "Deletes the account and its data. The App Store subscription goes on until you cancel it on your iPhone."
                : "Cancels any subscription and deletes the account and its data. Settings on this Mac stay.") {
                FormButton(account.busy == .delete ? "Deleting…" : "Delete…", role: .destructive) { deleting = true }
                    .disabled(account.busy != nil)
            }
        }
    }

    /// Asked once, after sign-in, at the end of the page: a source is one click, Other
    /// takes a line of text first. An answer or the close button hides it for good.
    private var heardFromQuestion: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Where did you hear about stew?")
                        .font(TypeScale.headline)
                        .foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(HeardFromWording.why)
                        .font(TypeScale.caption)
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button { account.skipHeardFrom() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Palette.secondary)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous).fill(Palette.hover))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Skip: stew does not ask again")
                .accessibilityLabel("Skip")
            }
            HeardFromChips(question: $account.heardFrom) { account.sendHeardFrom() }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Palette.formGroup))
        .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.025), radius: 1, y: 0.5)
    }

    @ViewBuilder
    private func subscribe(_ summary: AccountPlanSummary) -> some View {
        if account.paymentWait != nil {
            FormGroup(title: "Subscribe") {
                FormRow(label: "Checkout", hint: "Finish the checkout in your browser. This page updates by itself once the payment is through.") {
                    HStack(spacing: 10) {
                        AccountProgress(text: "Waiting for payment…")
                        FormButton("Stop waiting") { account.stopWaitingForPayment() }
                    }
                }
            }
        } else if !account.offers.isEmpty {
            let offers = account.offers
            // Until the user picks one: the interval of the plan they have, else the
            // first offer the server lists.
            let current = offers.first { $0.interval == account.account?.plan.interval }
            let chosen = offers.first { $0.url == chosenOffer } ?? current ?? offers[0]
            let saving = OfferPricing.yearlySaving(in: offers)
            VStack(alignment: .leading, spacing: 10) {
                Text("Subscribe")
                    .font(TypeScale.headline)
                    .foregroundStyle(Palette.text)
                    .padding(.leading, 2)
                    .accessibilityAddTraits(.isHeader)
                HStack(alignment: .top, spacing: 10) {
                    ForEach(offers, id: \.url) { offer in
                        PlanChoice(offer: offer, badge: offer.interval == .year ? saving?.text : nil, selected: offer.url == chosen.url) {
                            chosenOffer = offer.url
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 16) {
                    // The server's discount takes the voucher's place: Stripe applies
                    // one discount per checkout.
                    if let discount = chosen.discount {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Discount")
                                .font(TypeScale.captionMedium)
                                .foregroundStyle(Palette.secondary)
                            Text(discount.label)
                                .font(TypeScale.headline)
                                .foregroundStyle(Palette.text)
                            Hint("Applied at checkout. Once per account.")
                        }
                    } else if summary.asksForVoucher {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Voucher code")
                                .font(TypeScale.captionMedium)
                                .foregroundStyle(Palette.secondary)
                            TextField("Voucher code", text: $account.voucher, prompt: Text("Optional"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .frame(width: 200)
                            Hint("Applied at checkout.")
                        }
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 4) {
                        if summary.asksForVoucher || chosen.discount != nil {
                            // Lines the button up with the field beside it.
                            Text(verbatim: " ").font(TypeScale.captionMedium).accessibilityHidden(true)
                        }
                        FormButton(Self.subscribeTitle(chosen), role: .primary, external: true) { account.subscribe(chosen) }
                        Hint(summary.subscribeHint)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 300, alignment: .trailing)
                    }
                }
                if account.paymentOutcome == .gaveUp {
                    Notice(.error, "No payment came through in 10 minutes. If you paid, stew picks it up at its next check.", action: ("Check now", { account.refresh() }))
                }
            }
        }
    }

    /// "Subscribe monthly", "Subscribe yearly", or "Subscribe" for another plan.
    static func subscribeTitle(_ offer: AccountOffer) -> String {
        switch offer.interval {
        case .month: "Subscribe monthly"
        case .year: "Subscribe yearly"
        case .other: "Subscribe"
        }
    }
}

/// A plan to pick: its price and period, what it costs over time, and the yearly
/// saving the offers show.
struct PlanChoice: View {
    let offer: AccountOffer
    let badge: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        ChoiceCard(name: OfferPricing.name(offer), badge: badge, selected: selected, action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(OfferPricing.discountedPrice(of: offer) ?? OfferPricing.price(of: offer) ?? offer.label)
                    .font(.system(size: 24, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                // The full price, struck through, beside the discounted one.
                if OfferPricing.discountedPrice(of: offer) != nil, let full = OfferPricing.price(of: offer) {
                    Text(full)
                        .font(.system(size: 17, weight: .semibold))
                        .monospacedDigit()
                        .strikethrough()
                        .foregroundStyle(Palette.secondary)
                        .fixedSize()
                        .accessibilityLabel("was \(full)")
                }
                if OfferPricing.price(of: offer) != nil, let period = OfferPricing.period(of: offer) {
                    Text(period)
                        .font(TypeScale.callout)
                        .foregroundStyle(Palette.secondary)
                        .fixedSize()
                }
            }
            Text(OfferPricing.detail(offer))
                .font(TypeScale.caption)
                .foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The one form of "stew is waiting for something": a small spinner and a short line.
struct AccountProgress: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(TypeScale.callout)
                .foregroundStyle(Palette.secondary)
        }
    }
}
