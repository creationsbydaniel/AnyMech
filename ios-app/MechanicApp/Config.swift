import Foundation

/// App-wide configuration.
///
/// ============================================================
///  THE MECHANIC'S DOOR — HOSTED ON ROBRITE1 (2026-11-22)
/// ============================================================
/// The middleman lives on Daniel's server now, behind the
/// same double wall as Robrite and the Fox:
///
///     https://mech.162.243.109.188.sslip.io
///       → Caddy → 127.0.0.1:8792 (anymech.service)
///
/// Daniel moved the brain up himself on 2026-11-22 and saved
/// this app's own Meta key on the server's one-time /setup
/// page — the key lives ONLY on the server, never in this
/// app. The brain is Muse Ember, wired direct.
///
/// The gate key below is the app's client key (the X-Demo-Key
/// header the hosted /mech/* routes require — the middleman's
/// literal contract, same as Robrite's and the Fox's). In the
/// canonical source it is a placeholder; the build copy
/// Daniel receives carries the real value, injected at
/// packaging time. It is a door key for the app, NOT the
/// Meta API key.
enum Config {
    /// The app's name, everywhere the app names itself:
    /// AnyMech — locked by Daniel on 2026-11-20
    /// ("AnyMech.ai it is").
    static let appDisplayName = "AnyMech"
    /// The build stamp shown at the bottom of every screen
    /// (Daniel, 2026-11-25: "at the bottom of the screen
    /// where you'd normally see it — Build v1.0.6 or
    /// similar"). One constant, bumped each round: v1.0.6
    /// was build 16; v1.0.7 was build 17; v1.0.8 is build 18.
    static let buildStamp = "Build v1.0.17"

    /// The hosted middleman's door (Robrite1, see above).
    static let middlemanBaseURL = URL(string: "https://mech.162.243.109.188.sslip.io")!

    /// Client gate key for the hosted /mech/* routes
    /// (X-Demo-Key header). Placeholder in the canonical
    /// source — the delivered build copy carries the real
    /// value, injected when the build is packaged.
    static let mechGateKey = "__MECH_GATE_KEY__"

    /// Where the OBD tab sends a customer who doesn't own an
    /// adapter yet (Daniel, 2026-11-20: "wire in the OBD website
    /// link to buy in the app"). This is the exact Walmart
    /// listing for the recommended Veepeak OBDCheck BLE+ —
    /// sold by VEEPEAK INC, the same listing Daniel ordered
    /// the test unit from on 2026-11-20. The app sells
    /// nothing; the link just opens the store page in the
    /// browser. If the listing ever dies, this one line is
    /// the swap.
    static let recommendedAdapterBuyURL = URL(string: "https://www.walmart.com/ip/Veepeak-OBDCHECKBLE-Car-Bluetooth-OBD2-Scanner-Vehicles-Diagnostic-Tool-Wireless-Check-Engine-Code-Reader-for-iOS-and-Android/284020997")!

    /// The fallback buy door (Daniel, 2026-11-20: "If that link
    /// goes away we will go straight to their website") —
    /// Veepeak's own product page for the same OBDCheck BLE+.
    /// Shown in the OBD tab as the second door; if the Walmart
    /// listing ever dies outright, promote this one to
    /// `recommendedAdapterBuyURL` and the card follows.
    static let recommendedAdapterDirectBuyURL = URL(string: "https://veepeak.com/products/obdcheck-ble-plus")!

    /// Brain calls are full AI turns (a manual dig can take a
    /// while). Match the middlemen's own generous timeouts —
    /// don't cut the brain off mid-think.
    static let requestTimeout: TimeInterval = 180

    /// Photos per ask — same staging cap as the Fox v2.
    static let maxPhotos = 6

    /// The longest listen the app will capture (Enhanced
    /// Hearing, Brain Code §3). Thirty seconds of machine
    /// noise carries the clue; the cap keeps the upload small
    /// and the capture honest.
    static let maxListenSeconds: TimeInterval = 30
}
