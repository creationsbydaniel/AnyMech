# AnyMech — iOS App, Start Here (v0.3.0, build 5)

This is the **all-updates build** (2026-11-22): the app now
points at the **live brain on Robrite1** — no Mac middleman,
no Terminal window. Ask (photo-first, plus the new
**listening**), OBD (live data, trouble codes, and the new
**inspection readiness**), and My Jobs.

**What's new in this build**

- **Hosted brain.** `Config.swift` points at
  `https://mech.162.243.109.188.sslip.io` with the app's gate
  key baked into this build copy. Ember answers from the
  server, anywhere — the Mac is just the building bench now.
- **Enhanced Hearing (Brain Code §3).** The Ask tab has
  **Let the mechanic listen**: record up to 30 seconds of the
  machine's sound and it rides with your ask to Ember.
- **Scope lanes.** House / Auto / Small Engine / Heavy
  Equipment chips at the top of Ask — the app finally shows
  the full scope the brain already covers.
- **Inspection readiness** on the OBD tab (PID 01): light
  state, the computer's code count, and every monitor's
  ready / not-ready — and it rides to the brain with the codes.
- **Get the part** button on every live answer (§5): original
  number, crosses, and a cheaper route — never a guessed number.
- **The Mech Bot** is in the app (Ask tab banner).
- OBD help now tells customers to **skip the scanner app**
  their adapter's guide pushes — AnyMech is the app.

---

## Step 1 — Get the folder

You already have the download command from WALL.E — it lands
`anymech-v3-complete-2026-11-22.zip` on the Desktop and
unzips it to `anymech-v3-build`. **Leave the old AnyMech
folder on the Desktop alone** — it's the spare until this
build proves itself on the phone.

## Step 2 — Open the project

Quit Xcode first if it's open. Inside `anymech-v3-build`,
open `ios-app`, double-click **`MechanicApp.xcodeproj`**.
(It ships pre-generated — no XcodeGen step needed.)

## Step 3 — Signing team (if Xcode asks)

Project → **MechanicApp** target → **Signing &
Capabilities**: "Automatically manage signing" is checked
and the team is already set — **Barry Daniel Dayton, Team
ID MXN46SW94M**. Bundle ID **com.creationsbydaniel.mechanicapp**.

## Step 4 — Run it on your iPhone

Plug the iPhone into the Mac, pick it as the run target,
press **▶ Run**. No Config edits, no middleman to start —
the app talks to the server brain over the internet.
(The Simulator works too, but OBD needs the real phone,
the real adapter, and the real vehicle.)

First launch will ask for the **microphone** the first time
you tap Record — that's the listening feature; say yes.

## Step 5 — Grade it

- **Ask tab:** the Mech Bot's at the top. Tap a lane, type
  what's wrong, add photos, **Ask the mechanic** — the card
  should say **LIVE BRAIN** now, with a real Ember answer.
- **Listening:** on anything that makes a noise, use
  **Record the sound** (in a vehicle: radio off, phone in
  its holder), then ask. Grade whether the answer names the
  sound as a clue.
- **Get the part:** on a live answer, tap **Get the part** —
  original number, crosses, cheaper route.
- **Verdicts:** **That fixed it** / **Didn't fix it** still
  close the learning loop on every case; My Jobs keeps them.
- **OBD tab (real vehicle):** connect the Veepeak, read live
  data, **Check readiness**, read the codes, **Send to the
  brain** — the Kicks' **P0101** is the standing test case:
  the brain should explain it, name the likely causes in
  order, and make the safe-to-drive call, readiness included.

## Notes

- **The key** never lives in this app. The Meta key is on
  the server (you saved it there 2026-11-22); this build
  carries only the app's gate key.
- **TestFlight:** after the Dec 2 hackathon submission, per
  your call — none during the window.
- **App icon** is the Mech Bot now (added at Daniel's word
  right after packaging) — headlamp, face, OBD plug, and the
  homeowners • Professionals banner, cropped from the final
  branded art.
