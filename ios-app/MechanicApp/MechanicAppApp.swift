import SwiftUI
import UIKit

/// Put the keyboard away. The Ask and OBD cards are all text
/// fields on a scroll view — with no Done button and no
/// scroll-dismiss, the keyboard parked itself over the lower
/// cards and never left (field find, Daniel, 2026-11-22).
/// Every text view pairs this with a keyboard Done toolbar
/// and .scrollDismissesKeyboard(.interactively).
func dismissKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil, from: nil, for: nil)
}

@main
struct MechanicAppApp: App {
    /// The case list (the loop's memory on this phone).
    @StateObject private var jobStore = JobStore()
    /// The OBD adapter conversation — created once here so
    /// the connection survives tab switches.
    @StateObject private var elm = ELM327Client()
    /// The mechanic's parts dealer profile.
    @StateObject private var dealerStore = DealerStore()
    /// The signed-in account (the front door's session).
    @StateObject private var accountStore = AccountStore()
    /// The Pro add-on gate (access code, 2026-11-22).
    @StateObject private var proStore = ProStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(jobStore)
                .environmentObject(elm)
                .environmentObject(dealerStore)
                .environmentObject(accountStore)
                .environmentObject(proStore)
                // Build 19 (Daniel, 2026-11-26): the real
                // dark theme exists now — dark surfaces,
                // white font, pinned to dark so system
                // surfaces (tab bar, sheets, fields) match
                // the Theme tokens in daylight and at
                // sundown alike. (History: the app pinned
                // light after the 2026-11-22 "blank cases"
                // find, until this theme landed.)
                .preferredColorScheme(.dark)
        }
    }
}
