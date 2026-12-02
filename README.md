# AnyMech — the mechanic in your pocket

**From the house to the auto shop, to small engines.**

AnyMech is an AI mechanic for *everyone* — homeowners and professionals.
Snap a photo of the machine, its data plate, or the broken part — or plug in
a $10–30 Bluetooth OBD-II adapter — and **Torque**, the mechanic inside the
app, tells you what the problem means, what to check first, and in what
order. When the answer lands on a part, AnyMech digs up the original part
number, cross-referenced numbers, and a cheaper route when one exists.

A found problem already points to its solution.

Built for the **Muse Ember Hackathon** (Cerebral Valley, Nov 23 – Dec 2,
2026) on **Muse Ember** (`muse-ember-1.0`) via the Meta Model API — Ember
only, end to end.

## What it does

- **Ask** — photo-first diagnosis across four lanes: House (washers, dryers,
  dishwashers, fridges, ovens, water heaters, HVAC, disposals), Auto, Small
  Engine, Heavy Equipment. Follow-up questions stack on the same answer.
  Photo-first runs in reverse, too: when a customer isn't sure of their
  vehicle's year or body style, Torque shows a real reference photo —
  "Does yours look like this one?" — and the customer taps *That's mine*
  or *Not mine* instead of guessing at specs (build 22).
- **OBD** — connects to a customer-supplied BLE OBD-II adapter: full vehicle
  read (VIN decoded to year/make, calibration IDs, calibration verification
  numbers, in-use performance tracking, stored / pending / permanent codes,
  freeze frame, a live-data sweep of every reading the vehicle offers,
  Mode 06, readiness), plus a drive-along that finishes readiness monitors
  and watches for pending codes while you drive. Readings the adapter
  misses are retried, then named in the report as unread — never silently
  dropped. There is deliberately **no code-clearing button** — clearing a
  code you haven't fixed helps no one.
- **My Jobs** — every diagnosis becomes a job, and the whole conversation
  lives in it: follow-ups, photos, and voice notes sent from any screen
  save onto the job, so the case reads as one continuous record. Parts log
  as work-order lines (quantity, price, source), and a verdict button —
  *That fixed it* / *Still broken* — banks the outcome into the learning
  loop. Jobs remember their vehicle (VIN + latest scan), a re-scan of the
  same vehicle files itself into the open case instead of spawning a
  duplicate, and jobs can be merged into one case by hand — parts,
  conversations, and scans carried over, nothing re-typed. The whole app
  wears a dark theme with a white font, built for shop light and
  sundown alike.
- **Learning loop** — confirmed fixes become anonymized patterns
  (machine + symptom + fix), so the next person with the same machine gets
  a smarter answer. Patterns only bank on a real verdict, never on a guess.
  The bank works silently in the background — answers never carry a list
  of other people's jobs.
- **Accounts & Pro** — sign up / log in at the door. The app is
  full-featured for everyone; Pro unlocks the paid extras: the
  parts-supplier hookup (your own dealer's catalog, opened with the part
  number already copied), **Job Pricing** (markup, labor, totals, a
  suggested charge), and the **invoice form** — pull any case in the Pro
  section and build its invoice showing the customer only the mechanic's
  prices, never the store cost or the markup. Since build 20 the invoice
  goes **live**: one tap mints a real, payable Stripe invoice on the
  mechanic's own Stripe account (a restricted, server-side key that can
  create invoices and payment links but can never move money out), and
  the customer pays online from the link the app hands back. Since
  build 21, Pro is a platform, not a single shop: every Pro mechanic
  connects their OWN Stripe account from the Pro tab (Stripe Connect —
  Stripe's hosted onboarding collects their bank and identity; the app
  never touches either), and their invoices are minted on their own
  account and pay out to their own bank.

## Architecture

```
iPhone app (SwiftUI) ──HTTPS──> middleman (Python, hosted) ──> Meta Model API (Muse Ember)
                                     │
                                     ├─ Brain Code (the mechanic's rulebook, BRAIN-CODE.md)
                                     ├─ learning loop (cases → verdicts → patterns)
                                     └─ meter (every call logged: tokens in/out, cost)
```

- `ios-app/` — the SwiftUI app (iOS 17+, Xcode project included).
- `server/` — the middleman (`mechanic_middleman.py`) and the learning loop
  (`learning_loop.py`). The middleman holds the API key server-side; the app
  never sees it. A client gate key is injected at build time — the repo
  carries a placeholder (`__MECH_GATE_KEY__`), never a real key.
- `BRAIN-CODE.md` — Torque's complete rulebook: safety first, no
  part-number guessing, plain language, and the dig that turns a diagnosis
  into pickable parts with sources and prices.

## Cost

Ember is the whole point: a full brain call costs roughly **0.2¢**. The
server's meter logs every call with its token counts and cost; the running
development total stayed in the *cents* through the entire build. The token
trace ships with the submission.

## Running it

1. Host `server/` anywhere Python runs; set the Meta Model API key in the
   server environment (never in the app, never in this repo).
2. `Config.swift` points at the production middleman; to run your own,
   change that URL to your host and inject your own gate key in place of
   the `__MECH_GATE_KEY__` placeholder.
3. Open `ios-app/MechanicApp.xcodeproj`, pick your team, run on a device.
4. For OBD: any BLE OBD-II adapter (developed against the Veepeak OBDCheck
   BLE+). Don't pair it in iOS Settings — the app connects directly.

## Built by

Daniel Dayton — *Creations By Daniel*. Meta Model API Developer /
Independent Apple Developer. Every screen carries the line
"Developed by Daniel Dayton."

AnyMech is a working product, not a demo shell. Its foundation was laid
before the hackathon window (disclosed in the submission); during the
window it was proven live, on camera, on the builder's own 2020 Nissan
Kicks — a full OBD exam with the VIN read back by the car itself, every
monitor Ready, and code P0101 (MAF circuit) as the only fault standing —
and across the house lane on real appliances, from a smart lamp to a
vintage VillaWare waffle maker identified off its data plate.
