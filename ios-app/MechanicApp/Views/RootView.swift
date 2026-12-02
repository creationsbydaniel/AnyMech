import SwiftUI

/// The app's shape (2026-11-22): a front door first —
/// welcome, sign up, log in — then the tabs: Ask
/// (photo-first mechanic), OBD (the vehicle's own port),
/// My Jobs (the case list), and Pro (the add-on: its
/// features don't show up for everyone; an access code
/// that comes with purchase turns it on).
struct RootView: View {
    @EnvironmentObject private var accountStore: AccountStore

    var body: some View {
        if accountStore.isSignedIn {
            TabView {
                AskView()
                    .tabItem {
                        Label("Ask", systemImage: "wrench.and.screwdriver.fill")
                    }
                OBDView()
                    .tabItem {
                        Label("OBD", systemImage: "car.fill")
                    }
                MyJobsView()
                    .tabItem {
                        Label("My Jobs", systemImage: "list.bullet.clipboard.fill")
                    }
                HomeView()
                    .tabItem {
                        Label("My Home", systemImage: "house.fill")
                    }
                ProView()
                    .tabItem {
                        Label("Pro", systemImage: "crown.fill")
                    }
            }
            .tint(Theme.accent)
        } else {
            WelcomeView()
        }
    }
}

/// The front door: Torque up top, the promise in one
/// line, and the two ways in — create an account, or log
/// in to the one you have. Accounts live on the server;
/// the session persists on the phone until sign-out.
/// Daniel, 2026-11-24: the Meta name in fine print on every
/// screen, so any footage shot in the app lands on it
/// automatically — no staging, no narration needed.
struct PoweredByLine: View {
    var body: some View {
        VStack(spacing: 1) {
            Text("Powered by Meta Muse Ember 1.0")
                .font(.caption2)
                .foregroundStyle(Theme.inkSoft)
            Text(Config.buildStamp)
                .font(.caption2)
                .foregroundStyle(Theme.inkSoft)
            // The developer credit (Daniel, 2026-11-26):
            // "We also need to add the developer on there
            // somewhere." It rides this shared footer, so it
            // sits at the bottom of every screen, right with
            // the other two credit lines.
            Text("Developed by Daniel Dayton")
                .font(.caption2)
                .foregroundStyle(Theme.inkSoft)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

struct WelcomeView: View {
    @EnvironmentObject private var accountStore: AccountStore
    @State private var mode: Mode = .signup
    @State private var email = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var busy = false
    @State private var errorText: String?
    private let api = APIClient()

    enum Mode { case signup, login }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image("MechBot")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .padding(.top, 8)
                Text("AnyMech")
                    .font(.largeTitle.bold())
                    .foregroundStyle(Theme.steel)
                Text("For homeowners and Professionals — "
                     + "from the house to the auto shop.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.inkSoft)
                    .multilineTextAlignment(.center)
                Picker("How are you coming in?", selection: $mode) {
                    Text("Sign up").tag(Mode.signup)
                    Text("Log in").tag(Mode.login)
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _, _ in errorText = nil }
                VStack(spacing: 10) {
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .autocapitalization(.none)
                        .textFieldStyle(.roundedBorder)
                    SecureField("Password (8+ characters)", text: $password)
                        .textContentType(mode == .signup
                                         ? .newPassword : .password)
                        .textFieldStyle(.roundedBorder)
                    if mode == .signup {
                        SecureField("Confirm password", text: $confirm)
                            .textContentType(.newPassword)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                if let errorText {
                    Text(errorText)
                        .font(.footnote.bold())
                        .foregroundStyle(Theme.warnAmber)
                        .multilineTextAlignment(.center)
                }
                Button {
                    submit()
                } label: {
                    if busy {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(mode == .signup ? "Create my account"
                                             : "Log in")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(busy)
                Text(mode == .signup
                     ? "One account for the whole app. Pro is a "
                       + "separate add-on — its code goes in the "
                       + "Pro tab after you're in."
                     : "New here? Flip to Sign up — it takes "
                       + "twenty seconds.")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
                    .multilineTextAlignment(.center)
                PoweredByLine()
            }
            .padding()
        }
        .background(Theme.cream)
        .scrollDismissesKeyboard(.interactively)
    }

    private func submit() {
        let cleanEmail = email.trimmingCharacters(in: .whitespaces)
        guard !cleanEmail.isEmpty, !password.isEmpty else {
            errorText = "Email and password — both blanks "
                + "need filling."
            return
        }
        if mode == .signup {
            guard password.count >= 8 else {
                errorText = "Password needs at least 8 characters."
                return
            }
            guard password == confirm else {
                errorText = "The two passwords don't match."
                return
            }
        }
        busy = true
        errorText = nil
        Task {
            do {
                let result: MechAccountResponse
                if mode == .signup {
                    result = try await api.signup(email: cleanEmail,
                                                  password: password)
                } else {
                    result = try await api.login(email: cleanEmail,
                                                 password: password)
                }
                accountStore.signedIn(email: result.email,
                                      token: result.token)
            } catch let error as APIError {
                errorText = error.errorDescription
                    ?? "Something went wrong — try again."
            } catch {
                errorText = "Couldn't reach the server — check "
                    + "your connection and try again."
            }
            busy = false
        }
    }
}

/// The Pro tab: the add-on's home. Locked, it shows what
/// Pro adds and takes the access code that comes with
/// purchase. On, it holds the Pro extras — the parts
/// supplier hookup today, more as they're built — plus
/// the account line and sign-out.
struct ProView: View {
    @EnvironmentObject private var accountStore: AccountStore
    @EnvironmentObject private var proStore: ProStore
    @EnvironmentObject private var dealerStore: DealerStore
    @EnvironmentObject private var jobStore: JobStore
    @State private var codeText = ""
    @State private var codeError: String?
    @State private var showDealerEditor = false
    @State private var showCasePicker = false
    @State private var invoiceJob: JobCase?
    @State private var connectStatus: MechConnectStatusResponse?
    @State private var connectBusy = false
    @State private var connectError: String?
    @Environment(\.openURL) private var openURL
    private let api = APIClient()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    accountCard
                    if proStore.isProOn {
                        proOnCard
                        paymentsCard
                        dealerCard
                        invoiceCard
                    } else {
                        proLockedCard
                    }
                    PoweredByLine()
                }
                .padding()
            }
            .background(Theme.cream)
            .navigationTitle("Pro")
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Signed in as")
                .font(.caption2.bold())
                .foregroundStyle(Theme.inkSoft)
            Text(accountStore.email ?? "")
                .font(.subheadline.bold())
                .foregroundStyle(Theme.steel)
            Button("Sign out") {
                accountStore.signOut()
            }
            .font(.footnote)
            .tint(Theme.warnAmber)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var proLockedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("AnyMech Pro — the add-on", systemImage: "crown.fill")
                .font(.headline)
                .foregroundStyle(Theme.steel)
            Text("The app itself is full-featured for everyone. "
                 + "Pro adds the extras — the parts supplier "
                 + "hookup: your own dealer, their catalog one "
                 + "tap from every part on a job — Job "
                 + "Pricing: markups, labor, totals, and the "
                 + "invoice, right on the job — and Get Paid: "
                 + "connect your own Stripe account and send "
                 + "invoices your customers pay online, straight "
                 + "to your bank. More extras land here as "
                 + "they're built.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            Text("Pro comes with an access code when you buy "
                 + "it. Enter it here and Pro turns on for "
                 + "this phone.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            TextField("Access code (e.g. XXXX-XXXX)",
                      text: $codeText)
                .autocapitalization(.allCharacters)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { dismissKeyboard() }
                    }
                }
            if let codeError {
                Text(codeError)
                    .font(.caption.bold())
                    .foregroundStyle(Theme.warnAmber)
            }
            Button {
                if proStore.turnOn(code: codeText) {
                    codeError = nil
                    codeText = ""
                } else {
                    codeError = "That code doesn't check out — "
                        + "look it over and try again."
                }
            } label: {
                Label("Turn on Pro", systemImage: "key.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var proOnCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Pro is ON", systemImage: "crown.fill")
                .font(.headline)
                .foregroundStyle(Theme.fixedGreen)
            Text("The extras are live on this phone — the "
                 + "parts supplier below, and Job Pricing on "
                 + "every job. More land here as they're built.")
                .font(.footnote)
                .foregroundStyle(Theme.inkSoft)
            Button("Turn Pro off (testing)") {
                proStore.turnOff()
            }
            .font(.caption)
            .tint(Theme.warnAmber)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// Get Paid — Pro extra #3 (build 21, Daniel 2026-11-27:
    /// "not just for me — for everyone's use when they create
    /// and link to be paid"). Every Pro mechanic connects
    /// their OWN Stripe account (Stripe Connect): Stripe's
    /// own pages collect their bank and identity, their
    /// invoices are minted on their account, and payouts land
    /// in their bank. This card is the door + the status.
    private var paymentsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Get paid — your Stripe account",
                  systemImage: "banknote.fill")
                .font(.headline)
                .foregroundStyle(Theme.steel)
            if let status = connectStatus, status.connected {
                Label("Payments are ON — your invoices pay out "
                      + "to your bank.",
                      systemImage: "checkmark.circle.fill")
                    .font(.footnote.bold())
                    .foregroundStyle(Theme.fixedGreen)
                Text("Connected through Stripe. Customers pay "
                     + "your invoices online; the money is "
                     + "yours, on your account.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
            } else if let status = connectStatus,
                      status.stage == "in_progress" {
                Text("Your payment setup is started but not "
                     + "finished — Stripe still needs a few "
                     + "things from you before you can be paid.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                Button {
                    startConnect()
                } label: {
                    Label("Finish setting up payments",
                          systemImage: "arrow.right.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(connectBusy)
            } else {
                Text("Connect your own Stripe account and the "
                     + "invoices you send are paid online, "
                     + "straight to your bank. Stripe's own "
                     + "pages collect your bank and ID — "
                     + "AnyMech never sees or stores them.")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                Button {
                    startConnect()
                } label: {
                    Label("Set up payments",
                          systemImage: "link.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(connectBusy)
            }
            if connectBusy {
                ProgressView("Talking to Stripe…")
                    .font(.caption)
            } else if connectStatus != nil {
                Button("Check again") { refreshConnectStatus() }
                    .font(.caption)
                    .tint(Theme.accent)
            }
            if let connectError {
                Text(connectError)
                    .font(.caption)
                    .foregroundStyle(Theme.warnAmber)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onAppear { refreshConnectStatus() }
    }

    private func refreshConnectStatus() {
        guard let token = accountStore.token else { return }
        Task {
            if let status = try? await api.connectStatus(token: token) {
                connectStatus = status
            }
        }
    }

    private func startConnect() {
        guard let token = accountStore.token else {
            connectError = "Sign in first, then set up payments."
            return
        }
        connectBusy = true
        connectError = nil
        Task {
            do {
                let start = try await api.connectStart(token: token)
                if let url = URL(string: start.url) {
                    openURL(url)
                } else {
                    connectError = "Stripe sent back a link "
                        + "that won't open — tap again."
                }
            } catch let error as APIError {
                connectError = error.errorDescription
            } catch {
                connectError = "Couldn't reach the server — "
                    + "check your connection and tap again."
            }
            connectBusy = false
        }
    }

    /// The parts supplier hookup — Pro extra #1 (Daniel,
    /// 2026-11-22): the mechanic's dealer, set once, their
    /// catalog one tap from every part.
    private var dealerCard: some View {
        Button {
            showDealerEditor = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "building.2.crop.circle")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MY PARTS DEALER — PRO")
                        .font(.caption2.bold())
                        .foregroundStyle(Theme.inkSoft)
                    Text(dealerStore.profile.isSet
                         ? dealerStore.profile.name
                         : "Add your dealer — their catalog, one tap from every part")
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.steel)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(Theme.inkSoft)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.paper)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showDealerEditor) {
            DealerEditorSheet()
        }
        .sheet(isPresented: $showCasePicker) {
            InvoiceCasePicker { job in
                invoiceJob = job
            }
        }
        .sheet(item: $invoiceJob) { job in
            InvoiceFormView(job: job)
        }
    }

    /// The invoice door (Daniel, 2026-11-26): "They need an
    /// invoice form! A way to pull what case it is…" — pick
    /// the case here in the Pro section, the form opens with
    /// that case's numbers, customer prices only.
    private var invoiceCard: some View {
        Button {
            showCasePicker = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.fill")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Invoices")
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.steel)
                    Text("Pull a case and make its invoice — "
                         + "the customer sees your prices, "
                         + "never your cost.")
                        .font(.caption)
                        .foregroundStyle(Theme.inkSoft)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(Theme.inkSoft)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Theme.paper)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

/// Pick the case an invoice is for (Daniel, 2026-11-26:
/// the form needs "a way to pull what case it is").
struct InvoiceCasePicker: View {
    @EnvironmentObject private var jobStore: JobStore
    @Environment(\.dismiss) private var dismiss
    let onPick: (JobCase) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if jobStore.jobs.isEmpty {
                    Text("No cases yet — once a job is saved, "
                         + "it can be pulled here for its invoice.")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSoft)
                        .padding()
                } else {
                    List(jobStore.jobs) { job in
                        Button {
                            onPick(job)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(job.machineLabel)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(Theme.steel)
                                    Spacer()
                                    Text(job.date, style: .date)
                                        .font(.caption)
                                        .foregroundStyle(Theme.inkSoft)
                                }
                                Text(job.question)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.inkSoft)
                                    .lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            }
            .background(Theme.cream)
            .navigationTitle("Pick the case")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

/// The invoice form itself (Daniel, 2026-11-26): filled
/// from the pulled case's SAVED pricing — parts billed at
/// the customer price (cost + the job's markup), labor as
/// set on the job. The store price (his cost) and the
/// markup NEVER appear on this form or in the text it
/// copies/shares: the customer sees the mechanic's price,
/// full stop. If the case's pricing isn't set yet, the
/// form says so and sends him back to the job's pricing
/// card rather than ever billing at cost.
struct InvoiceFormView: View {
    let job: JobCase
    @Environment(\.dismiss) private var dismiss
    @State private var customerName = ""
    @State private var copied = false

    private var markupFactor: Double? {
        job.partsMarkupPercent.map { 1 + $0 / 100 }
    }

    private func customerUnit(_ part: InstalledPart) -> Double? {
        guard let cost = part.unitPrice, let factor = markupFactor
        else { return nil }
        return cost * factor
    }

    private var pricedParts: [InstalledPart] {
        job.parts.filter { $0.unitPrice != nil }
    }

    /// True when the case carries numbers an invoice can
    /// honestly be built from.
    private var pricingReady: Bool {
        if !pricedParts.isEmpty && markupFactor == nil {
            return false
        }
        return !job.parts.isEmpty || job.laborCharge != nil
    }

    private var partsTotal: Double? {
        guard !pricedParts.isEmpty, markupFactor != nil else {
            return nil
        }
        return pricedParts.reduce(0) { sum, part in
            sum + (customerUnit(part) ?? 0) * Double(part.quantity)
        }
    }

    private var grandTotal: Double? {
        guard pricingReady,
              partsTotal != nil || job.laborCharge != nil
        else { return nil }
        return (partsTotal ?? 0) + (job.laborCharge ?? 0)
    }

    private var invoiceText: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        var lines: [String] = []
        lines.append("INVOICE — AnyMech job")
        lines.append("Date: \(formatter.string(from: Date()))")
        if !customerName.isEmpty {
            lines.append("Bill to: \(customerName)")
        }
        lines.append("Machine: \(job.machineLabel)")
        lines.append("Case: \(job.id)")
        lines.append("")
        lines.append("Work: \(job.question)")
        lines.append("")
        if job.parts.isEmpty {
            lines.append("Parts: none logged")
        } else {
            lines.append("Parts:")
            for part in job.parts {
                var line = "  \(part.name)"
                if let number = part.partNumber, !number.isEmpty {
                    line += " (#\(number))"
                }
                if let billed = customerUnit(part) {
                    line += String(format: " × %d @ $%.2f = $%.2f",
                                   part.quantity, billed,
                                   billed * Double(part.quantity))
                } else {
                    line += " × \(part.quantity)"
                }
                lines.append(line)
            }
            if let partsTotal {
                lines.append(String(format: "Parts total: $%.2f",
                                    partsTotal))
            }
        }
        if let labor = job.laborCharge {
            lines.append(String(format: "Labor: $%.2f", labor))
        }
        if let grandTotal {
            lines.append(String(format: "TOTAL: $%.2f", grandTotal))
        }
        lines.append("")
        lines.append("Developed by Daniel Dayton")
        return lines.joined(separator: "\n")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Invoice")
                        .font(.title2.bold())
                        .foregroundStyle(Theme.steel)
                    Text("Case \(job.id) · \(job.machineLabel)")
                        .font(.caption)
                        .foregroundStyle(Theme.inkSoft)
                    TextField("Customer name (Bill to)",
                              text: $customerName)
                        .textFieldStyle(.roundedBorder)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Work")
                            .font(.caption2.bold())
                            .foregroundStyle(Theme.inkSoft)
                        Text(job.question)
                            .font(.subheadline)
                            .foregroundStyle(Theme.steel)
                    }
                    if !pricingReady {
                        Text("This case doesn't have its pricing "
                             + "set yet. Open the job and set the "
                             + "markup and labor in its pricing "
                             + "card, then pull the case here — "
                             + "an invoice never bills at your "
                             + "store cost.")
                            .font(.footnote.bold())
                            .foregroundStyle(Theme.warnAmber)
                    } else {
                        if !job.parts.isEmpty {
                            Text("Parts")
                                .font(.caption2.bold())
                                .foregroundStyle(Theme.inkSoft)
                            ForEach(job.parts) { part in
                                HStack {
                                    Text(part.name)
                                        .font(.subheadline)
                                        .foregroundStyle(Theme.steel)
                                    Spacer()
                                    if let billed = customerUnit(part) {
                                        Text("× \(part.quantity) @ "
                                             + String(format: "$%.2f",
                                                      billed))
                                            .font(.subheadline)
                                            .foregroundStyle(Theme.steel)
                                    }
                                }
                            }
                        }
                        if let partsTotal {
                            invoiceRow("Parts total", partsTotal)
                        }
                        if let labor = job.laborCharge {
                            invoiceRow("Labor", labor)
                        }
                        if let grandTotal {
                            Divider()
                            HStack {
                                Text("TOTAL")
                                    .font(.headline)
                                    .foregroundStyle(Theme.steel)
                                Spacer()
                                Text(String(format: "$%.2f", grandTotal))
                                    .font(.headline)
                                    .foregroundStyle(Theme.steel)
                            }
                        }
                        HStack(spacing: 10) {
                            Button {
                                UIPasteboard.general.string = invoiceText
                                copied = true
                            } label: {
                                Label(copied ? "Copied ✓"
                                             : "Copy the invoice",
                                      systemImage: "doc.on.doc")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            ShareLink(item: invoiceText) {
                                Label("Share", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    PoweredByLine()
                }
                .padding()
            }
            .background(Theme.cream)
            .navigationTitle("Invoice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func invoiceRow(_ label: String, _ value: Double) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(Theme.steel)
            Spacer()
            Text(String(format: "$%.2f", value))
                .font(.subheadline)
                .foregroundStyle(Theme.steel)
        }
    }
}
