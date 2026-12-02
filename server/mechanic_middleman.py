#!/usr/bin/env python3
"""AnyMech middleman — the brain layer.

Built 2026-11-20 at Daniel's word ("start the build with everything so
far and make sure from the start the learning loop is at its max").
The mechanic's rulebook is the Brain Code file one folder up
(mechanic-brain-code-v1.md); this server loads it as the system prompt
on every call, so the file IS the brain.

Brain: Muse Ember via the Meta Model API — EMBER ONLY (Brain Code §11;
this app is the Muse Ember Hackathon entry).

Transport (how the API key reaches a call — the key is NEVER in this file):
  MECH_TRANSPORT=off    (DEFAULT) — no live calls at all. /mech/ask
      returns a clearly-marked OFFLINE response that still runs the
      full learning-loop path: patterns consulted first, case logged.
      This is the mode until Daniel wires this app's own key.
  MECH_TRANSPORT=direct — the server reads the key from META_API_KEY
      or MECH_KEY_FILE and posts to api.meta.ai directly (the hosted
      deployment shape, same as the Fox's Robrite1 wiring).

Endpoints:
  GET  /health        -> {ok, model, transport, brain, learning_loop}
  POST /mech/ask      -> {text, machine?, symptom?, photos?, audio?,
                         obd?}  (audio = {audio_base64, format} — the
                         Enhanced Hearing listen, Brain Code §3; Ember
                         takes audio input per Meta's model docs)
                         patterns consulted BEFORE answering (Brain
                         Code §12), case logged, structured answer
                         {reply, mode, case_id, patterns_consulted,
                         cost_usd, usage}
  POST /mech/outcome  -> {case_id, outcome, fix?, notes?} records the
                         outcome; a confirmed fix feeds the pattern bank
  GET  /mech/patterns -> ?make=&model=&symptom=  banked patterns that
                         match (the same lookup /mech/ask performs)
  GET  /mech/meter    -> running token totals from meter.jsonl

CLI test mode (no server):
  python3 mechanic_middleman.py test-ask "mower won't start"
  python3 mechanic_middleman.py test-loop   (offline learning-loop round trip)

Serve mode:
  python3 mechanic_middleman.py serve [port]   (default 8792, localhost only)
"""
from __future__ import annotations  # runs on Python 3.9 (Daniel's Mac) as well as 3.12
import hashlib
import base64
import json
import os
import re
import secrets
import sys
import time
import urllib.parse
import urllib.request
from html.parser import HTMLParser
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import learning_loop  # noqa: E402  (Brain Code §12, the loop at max)

BRAIN_CODE = HERE.parent / "mechanic-brain-code-v1.md"
METER_FILE = HERE / "meter.jsonl"
HACKATHON_FILE = HERE / "hackathon_budget.json"
USERS_FILE = HERE / "users.json"
MEMORY_FILE = HERE / "user_memory.json"
HOME_FILE = HERE / "home_items.json"


# ---------------------------------------------------------------------
# Accounts — the face of the app (Daniel, 2026-11-22: sign-up page,
# login, "the whole run down"). Email + password accounts stored
# HERE on the server: passwords are PBKDF2-hashed with a per-user
# salt (never plaintext, never logged); a login issues a random
# session token (90 days). The app's gate key still guards every
# /mech/* route — an account token is identity, layered on top.
# ---------------------------------------------------------------------

def _load_users() -> dict:
    try:
        return json.loads(USERS_FILE.read_text(encoding="utf-8"))
    except Exception:
        return {"users": {}, "tokens": {}}


def _save_users(store: dict) -> None:
    USERS_FILE.write_text(json.dumps(store, indent=1), encoding="utf-8")
    os.chmod(USERS_FILE, 0o600)


def _hash_password(password: str, salt_hex: str) -> str:
    return hashlib.pbkdf2_hmac(
        "sha256", password.encode("utf-8"),
        bytes.fromhex(salt_hex), 200_000).hex()


def _issue_token(store: dict, email: str) -> str:
    token = secrets.token_hex(32)
    store["tokens"][token] = {
        "email": email, "expires": time.time() + 90 * 24 * 3600}
    return token


def mech_signup(data: dict) -> tuple[int, dict]:
    email = str(data.get("email", "")).strip().lower()
    password = str(data.get("password", ""))
    if "@" not in email or "." not in email.split("@")[-1]:
        return 400, {"error": "that email doesn't look right"}
    if len(password) < 8:
        return 400, {"error": "password needs at least 8 characters"}
    store = _load_users()
    if email in store["users"]:
        return 409, {"error": "an account with that email already "
                              "exists — log in instead"}
    salt = secrets.token_hex(16)
    store["users"][email] = {
        "salt": salt, "hash": _hash_password(password, salt),
        "created": time.time(), "pro": False}
    token = _issue_token(store, email)
    _save_users(store)
    return 200, {"ok": True, "email": email, "token": token}


def mech_login(data: dict) -> tuple[int, dict]:
    email = str(data.get("email", "")).strip().lower()
    password = str(data.get("password", ""))
    store = _load_users()
    user = store["users"].get(email)
    if (user is None or not secrets.compare_digest(
            _hash_password(password, user["salt"]), user["hash"])):
        return 401, {"error": "email or password doesn't match"}
    token = _issue_token(store, email)
    _save_users(store)
    return 200, {"ok": True, "email": email, "token": token}


# ---------------------------------------------------------------------
# FF34 — Torque's memory of the user (Daniel, 2026-11-29): "it needs
# to know what you talk about regardless and store the memory... it
# don't have to be a job to be in the learning loop. Everything it
# comes through there is a learning loop."
#
# The pattern bank (§12) learns about MACHINES, anonymized. This is
# the other half: what Torque talked about with THIS user — the
# machines they showed him, the ground they covered — stored per
# account on the server and handed back to him on every ask, Job or
# Info only alike. Before this, a fresh chat started him cold and a
# user who'd shown him their e-bike that morning got "I don't have
# that saved" by evening — Daniel: "people would think it's a dumb
# Ai bot." Identity rides the ask as `token` (the account session);
# no token, no memory — the ask still answers.
# ---------------------------------------------------------------------

MEMORY_MAX_EPISODES = 20
MEMORY_MAX_TURNS = 40
MEMORY_BRIEF_EPISODES = 6


def _load_memory() -> dict:
    try:
        return json.loads(MEMORY_FILE.read_text(encoding="utf-8"))
    except Exception:
        return {}


def _save_memory(store: dict) -> None:
    # Memory is background plumbing: a failed write must never
    # fail the user's ask (proven the hard way in the FF34 proof —
    # a root-owned memory file 500'd two good answers).
    try:
        MEMORY_FILE.write_text(json.dumps(store, indent=1),
                               encoding="utf-8")
        os.chmod(MEMORY_FILE, 0o600)
    except OSError:
        pass


def _is_follow_up(data: dict, text: str) -> bool:
    """A continuation of the conversation already open, vs an opener:
    the app's surfaces compose follow-ups with symptom "follow-up" /
    "part offer" and the 'Follow-up on the same job' lead-in."""
    symptom = (data.get("symptom") or "").strip().lower()
    if symptom in ("follow-up", "part offer"):
        return True
    return text.startswith("Follow-up on the same job")


def _memory_remember(email: str, data: dict, case_id: str,
                     reply: str) -> None:
    """Bank one turn of conversation in the user's memory — every
    ask, Job or Info only (Daniel's rule). Openers start an episode;
    follow-ups extend the open one."""
    if not email:
        return
    text = (data.get("text") or "").strip()
    machine = data.get("machine") or {}
    store = _load_memory()
    episodes = store.setdefault(email, [])
    turn = {
        "q": text[:500],
        "a": (reply or "")[:1500],
        "case_id": case_id,
        "ts": time.time(),
    }
    if episodes and _is_follow_up(data, text):
        ep = episodes[-1]
        ep["turns"].append(turn)
        ep["turns"] = ep["turns"][-MEMORY_MAX_TURNS:]
        ep["case_ids"].append(case_id)
        ep["updated"] = time.time()
        if machine:
            ep["machine"] = machine
            ep["machine_label"] = _machine_context(machine)
    else:
        episodes.append({
            "started": time.time(),
            "updated": time.time(),
            "machine": machine,
            "machine_label": _machine_context(machine),
            "mode": (data.get("mode") or ""),
            "case_ids": [case_id],
            "turns": [turn],
            "outcome": None,
        })
    store[email] = episodes[-MEMORY_MAX_EPISODES:]
    _save_memory(store)


def _memory_brief(email: str) -> str:
    """The digest handed to the brain ahead of the ask: what this
    user and Torque have already talked about, newest last — the
    machines, the questions, where each one landed."""
    if not email:
        return ""
    episodes = _load_memory().get(email) or []
    if not episodes:
        return ""
    lines = [
        "YOUR MEMORY OF THIS USER — earlier conversations with this "
        "same person, Job and Info-only alike. This is your memory, "
        "not the pattern bank: the machines they showed you and the "
        "ground you covered together.",
    ]
    for ep in episodes[-MEMORY_BRIEF_EPISODES:]:
        when = time.strftime("%a %b %d",
                             time.localtime(ep.get("started", 0)))
        label = ep.get("machine_label") or "machine not named"
        head = f"- {when} — {label}."
        turns = ep.get("turns") or []
        if turns:
            head += f" They asked: \"{turns[0]['q'][:220]}\""
            if len(turns) > 1:
                head += (f" The talk ran {len(turns)} turns; the last "
                         f"thing they said: \"{turns[-1]['q'][:220]}\"")
            head += f" Your last word on it: \"{turns[-1]['a'][:300]}\""
        if ep.get("outcome"):
            head += f" (Outcome: {ep['outcome']}.)"
        lines.append(head)
    lines.append(
        "If they refer to an earlier machine or conversation and it "
        "is in this memory, answer from it like you remember — "
        "because you do. Never tell them you don't have it saved "
        "when it is here. If it is not here, say so plainly, as "
        "always.")
    return "\n".join(lines)


def _memory_note_outcome(case_id: str, outcome: str) -> None:
    """Stamp a verdict onto the memory episode that holds the case,
    so the memory knows how the job landed, not just that it ran."""
    store = _load_memory()
    for email, episodes in store.items():
        for ep in episodes:
            if case_id in (ep.get("case_ids") or []):
                ep["outcome"] = outcome
                _save_memory(store)
                return


# ---------------------------------------------------------------------
# Build 27 (2026-12-01) — FF35 + the Home shelf (Brain Code §14).
# Daniel's rule: "Needs to able too move his on files." Caught the
# night of Nov 30: in an Info-only chat about his dryer, he asked
# Torque to file the dryer's plate photo into the dryer case in Jobs
# and Torque refused — a wall between Info and Jobs for the same
# machine. Two halves here:
#
#   THE HOME SHELF — a homeowner logs each appliance/gadget ONCE
#   (a photo of the item + a photo of its sticker: make/model/serial
#   read off the plate) and taps it for help from then on. Items
#   live per account in home_items.json, next to the FF34 memory.
#
#   THE FILING HAND — when Torque files something he ends his reply
#   with [[FILE: <what> -> <target>]] (the SHOW_REF/SEARCH directive
#   convention). The middleman strips the directive, records the
#   filing against the target, and returns it in the ask response
#   as `filings` so the app can attach the actual photo on its side
#   (photo bytes live in the app; the server keeps the record).
#   Targets: the user's Home items, the app's own job cases (the
#   app passes them per ask as `file_targets`: [{id, label}]),
#   or THIS CASE — the case the current ask just opened.
# ---------------------------------------------------------------------

FILINGS_MAX = 100
_FILE_RE = re.compile(r"\[\[FILE:\s*(.+?)\s*->\s*(.+?)\]\]",
                      re.IGNORECASE | re.DOTALL)


def _load_home() -> dict:
    try:
        return json.loads(HOME_FILE.read_text(encoding="utf-8"))
    except Exception:
        return {}


def _save_home(store: dict) -> None:
    # Same fail-soft rule as memory: a failed write must never
    # fail the user's ask.
    try:
        HOME_FILE.write_text(json.dumps(store, indent=1),
                             encoding="utf-8")
        os.chmod(HOME_FILE, 0o600)
    except OSError:
        pass


def _home_bucket(store: dict, email: str) -> dict:
    return store.setdefault(email, {"items": [], "filings": []})


def mech_home_add(data: dict) -> tuple[int, dict]:
    """Log one item on the user's Home shelf — once and done."""
    ident = _user_for_token(data)
    if not ident:
        return 401, {"error": "account required"}
    email = ident[0]
    tab = str(data.get("tab", "appliance")).strip().lower()
    if tab not in ("appliance", "gadget"):
        tab = "appliance"
    name = str(data.get("name", "")).strip() or "Unnamed item"
    facts = data.get("facts") or {}
    if not isinstance(facts, dict):
        facts = {}
    item = {
        "id": "home_" + secrets.token_hex(4),
        "tab": tab,
        "name": name,
        "facts": {k: str(facts.get(k, "")).strip()
                  for k in ("make", "model", "serial", "notes")
                  if str(facts.get(k, "")).strip()},
        "has_item_photo": bool(data.get("item_photo")),
        "has_plate_photo": bool(data.get("plate_photo")),
        "created": time.time(),
    }
    store = _load_home()
    bucket = _home_bucket(store, email)
    bucket["items"].append(item)
    _save_home(store)
    return 200, {"ok": True, "item": item}


def mech_home_list(data: dict) -> tuple[int, dict]:
    ident = _user_for_token(data)
    if not ident:
        return 401, {"error": "account required"}
    bucket = _load_home().get(ident[0]) or {}
    return 200, {"ok": True,
                 "items": bucket.get("items") or [],
                 "filings": (bucket.get("filings") or [])[-20:]}


def _record_filing(email: str, what: str, target_type: str,
                   target_id: str, target_label: str,
                   case_id: str) -> dict:
    rec = {
        "id": "file_" + secrets.token_hex(4),
        "what": what,
        "target_type": target_type,
        "target_id": target_id,
        "target_label": target_label,
        "case_id": case_id,
        "ts": time.time(),
    }
    if email:
        store = _load_home()
        bucket = _home_bucket(store, email)
        bucket["filings"].append(rec)
        bucket["filings"] = bucket["filings"][-FILINGS_MAX:]
        if target_type == "home":
            for item in bucket["items"]:
                if item["id"] == target_id:
                    item.setdefault("attachments", []).append({
                        "what": what, "case_id": case_id,
                        "ts": rec["ts"],
                    })
        _save_home(store)
    return rec


def _resolve_filing(email: str, data: dict, what: str,
                    target_raw: str, case_id: str):
    """Match Torque's named target to a real shelf item, one of the
    app's job cases, or this ask's own case. Returns the filing
    record, or a record flagged unresolved — never raises."""
    raw = (target_raw or "").strip()
    low = raw.lower()
    if low in ("this case", "the case", "this job", "the job",
               "case", "job"):
        return _record_filing(email, what, "case", case_id,
                              "this case", case_id)
    if email:
        bucket = _load_home().get(email) or {}
        for item in bucket.get("items") or []:
            if (item["id"] == raw
                    or item["name"].lower() == low
                    or low in item["name"].lower()):
                return _record_filing(email, what, "home", item["id"],
                                      item["name"], case_id)
    for tgt in data.get("file_targets") or []:
        if not isinstance(tgt, dict):
            continue
        tid = str(tgt.get("id", ""))
        label = str(tgt.get("label", ""))
        if tid == raw or label.lower() == low or low in label.lower():
            return _record_filing(email, what, "case", tid, label,
                                  case_id)
    rec = {"what": what, "target_type": None, "target_id": "",
           "target_label": raw, "case_id": case_id,
           "unresolved": True, "ts": time.time()}
    if email:
        store = _load_home()
        bucket = _home_bucket(store, email)
        bucket["filings"].append(rec)
        bucket["filings"] = bucket["filings"][-FILINGS_MAX:]
        _save_home(store)
    return rec


def mech_file(data: dict) -> tuple[int, dict]:
    """App-initiated filing (the same hand, pulled by the app
    instead of by Torque's directive)."""
    ident = _user_for_token(data)
    if not ident:
        return 401, {"error": "account required"}
    what = str(data.get("what", "")).strip() or "photo"
    target = str(data.get("target", "")).strip()
    if not target:
        return 400, {"error": "target required"}
    rec = _resolve_filing(ident[0], data, what, target,
                          str(data.get("case_id", "")))
    return 200, {"ok": True, "filing": rec}


def _extract_filing(reply: str):
    """Pull one [[FILE: what -> target]] directive out of a reply.
    Returns (clean_reply, (what, target) or None) — the directive
    never reaches the user's screen."""
    m = _FILE_RE.search(reply or "")
    if not m:
        return reply, None
    clean = _FILE_RE.sub("", reply, count=1)
    while "\n\n\n" in clean:
        clean = clean.replace("\n\n\n", "\n\n")
    return clean.strip(), (m.group(1).strip(), m.group(2).strip())


def _shelf_brief(email: str, file_targets) -> str:
    """What Torque can file into, handed to him ahead of the ask:
    the user's Home shelf and the app's job cases for this user.
    Empty when there is nothing to file into — the brief stays out
    of the prompt entirely."""
    lines = []
    if email:
        bucket = _load_home().get(email) or {}
        items = bucket.get("items") or []
        if items:
            lines.append(
                "THIS USER'S HOME SHELF — the appliances and "
                "gadgets they have logged with you (Brain Code "
                "§14). When they ask about one of these, it is "
                "already pinned: answer from its plate facts.")
            for item in items:
                facts = item.get("facts") or {}
                desc = " ".join(
                    str(facts.get(k, "")) for k in
                    ("make", "model")).strip()
                serial = facts.get("serial", "")
                line = (f"- [{item['tab']}] {item['name']}"
                        + (f" — {desc}" if desc else "")
                        + (f" (serial {serial})" if serial else ""))
                lines.append(line)
    targets = []
    if email:
        bucket = _load_home().get(email) or {}
        for item in bucket.get("items") or []:
            targets.append(item["name"])
    for tgt in file_targets or []:
        if isinstance(tgt, dict) and tgt.get("label"):
            targets.append(str(tgt["label"]))
    if targets:
        lines.append(
            "FILING (§14): you can file a photo or a fact into any "
            "of these, by name: " + "; ".join(targets)
            + ". To file, end your reply with "
            "[[FILE: <what> -> <name>]] and say in your words where "
            "it went. The directive line itself is plumbing — the "
            "user never sees it.")
    return "\n".join(lines)


# Exact Ember model id confirmed 2026-11-21 against Meta's own docs
# (dev.meta.ai/docs/muse-ember: Standard mode model ID `muse-ember-1.0`);
# the old placeholder "muse-ember" returned HTTP 404 from api.meta.ai.
# MECH_MODEL still overrides without a code change.
MODEL = os.environ.get("MECH_MODEL", "muse-ember-1.0")
TRANSPORT = os.environ.get("MECH_TRANSPORT", "off")
API_BASE = "https://api.meta.ai/v1"

# Hosted-deployment wiring (same pattern as the Fox, 2026-11-18; every
# knob is env-gated and inert in local setups, which set none of them):
#   MECH_KEY_FILE        — file the server reads the key from when the
#                          env var itself is unset (one-time /setup page).
#   MECH_CLIENT_KEY_FILE — when set, /mech/* routes require an X-Demo-Key
#                          header matching this file (never an open door).
#   MECH_SETUP_CODE      — when set AND no key file exists yet, /setup
#                          serves a one-time key-entry page gated by this
#                          code. The moment a key saves, /setup is 404.
KEY_FILE = os.environ.get("MECH_KEY_FILE", "")
CLIENT_KEY_FILE = os.environ.get("MECH_CLIENT_KEY_FILE", "")
SETUP_CODE = os.environ.get("MECH_SETUP_CODE", "")

# Ember pricing (patched 2026-11-21): Meta's published rate card for
# muse-ember-1.0 — $0.10 / $0.50 per million input / output tokens for
# prompts up to 200K input tokens; $0.30 / $1.50 above 200K (the higher
# tier applies to the whole request). Env MECH_RATE_IN / MECH_RATE_OUT
# still override both tiers. Non-Ember models keep the honest zero
# until their own published rates are wired the same way.
EMBER_RATE_IN = 0.10
EMBER_RATE_OUT = 0.50
EMBER_LONG_RATE_IN = 0.30
EMBER_LONG_RATE_OUT = 1.50
EMBER_LONG_CONTEXT_TOKENS = 200_000


def _rates(prompt_tokens: int) -> tuple[float, float]:
    if "MECH_RATE_IN" in os.environ or "MECH_RATE_OUT" in os.environ:
        return (float(os.environ.get("MECH_RATE_IN", "0")),
                float(os.environ.get("MECH_RATE_OUT", "0")))
    if MODEL.startswith("muse-ember"):
        if prompt_tokens > EMBER_LONG_CONTEXT_TOKENS:
            return EMBER_LONG_RATE_IN, EMBER_LONG_RATE_OUT
        return EMBER_RATE_IN, EMBER_RATE_OUT
    return 0.0, 0.0


# Input size cap (safety test 2026-11-21, finding #1): reject oversized
# bodies with 413 before reading or parsing them — an oversized prompt
# is a token/money burn vector with the live brain on. Raised from
# 256 KB to 1 MB on 2026-11-22 for the all-updates build: a 30-second
# listen (base64 AAC) plus staged photos legitimately outgrow 256 KB;
# the cap still stands well below burn territory.
MAX_BODY_BYTES = 3 * 1024 * 1024  # raised 2026-11-24 fix round (FF11/FF12): full-size photos + 30s WAV listens (~1.28MB base64) legitimately outgrow 1MB; still far below burn territory

BUDGETS = {"ask": 3000}


def system_prompt() -> str:
    """The Brain Code file is the brain. Load it whole as the system prompt."""
    text = BRAIN_CODE.read_text(encoding="utf-8")
    return (
        "You are operating under the AnyMech Brain Code below. Follow it exactly.\n\n"
        + text
    )


def meter(endpoint: str, usage: dict) -> float:
    prompt = usage.get("prompt_tokens", usage.get("input_tokens", 0))
    completion = usage.get("completion_tokens", usage.get("output_tokens", 0))
    rate_in, rate_out = _rates(prompt)
    cost = (prompt * rate_in + completion * rate_out) / 1_000_000
    row = {
        "ts": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "endpoint": endpoint,
        "model": MODEL,
        "prompt_tokens": prompt,
        "completion_tokens": completion,
        "cost_usd": round(cost, 6),
    }
    with METER_FILE.open("a", encoding="utf-8") as f:
        f.write(json.dumps(row) + "\n")
    return cost


def _hackathon_cfg() -> dict:
    try:
        return json.loads(HACKATHON_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def hackathon_spend() -> float:
    """USD spent on Ember calls since the hackathon credits landed
    (window_start in hackathon_budget.json), from the meter rows."""
    cfg = _hackathon_cfg()
    start = cfg.get("window_start", "")
    if not start or not METER_FILE.exists():
        return 0.0
    total = 0.0
    for line in METER_FILE.read_text(encoding="utf-8").splitlines():
        if line.strip():
            row = json.loads(line)
            if row.get("ts", "") >= start:
                total += row.get("cost_usd", 0)
    return round(total, 6)


def budget_guard() -> None:
    """Hackathon $10 hard stop (armed 2026-11-24, the morning the credits
    landed): refuse live Ember calls once window spend reaches the stop
    line, so the entry can never cross the $10 credit cap -- over the cap
    means disqualification under the Official Rules."""
    cfg = _hackathon_cfg()
    if not cfg:
        return
    stop = float(cfg.get("stop_usd", 9.9))
    spent = hackathon_spend()
    if spent >= stop:
        raise RuntimeError(
            f"HACKATHON BUDGET STOP: ${spent:.2f} of the $10.00 hackathon "
            "credits spent -- live calls paused so the entry stays eligible.")


def _read_secret_file(path: str) -> str:
    try:
        return Path(path).read_text(encoding="utf-8").strip()
    except OSError:
        return ""


def meta_api_key() -> str:
    key = os.environ.get("META_API_KEY", "")
    if not key and KEY_FILE:
        key = _read_secret_file(KEY_FILE)
    return key


def brain_online() -> bool:
    return TRANSPORT == "direct" and bool(meta_api_key())


def setup_open() -> bool:
    """The one-time key-entry page lives only until a key exists."""
    return bool(SETUP_CODE) and bool(KEY_FILE) and not Path(KEY_FILE).exists()


def _transport(body: dict) -> dict:
    if TRANSPORT != "direct":
        raise RuntimeError("transport is off — no live brain wired")
    key = meta_api_key()
    if not key:
        raise RuntimeError("MECH_TRANSPORT=direct but no key is set")
    req = urllib.request.Request(
        API_BASE + "/chat/completions",
        data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json",
                 "Authorization": "Bearer " + key},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        # Fix round 2026-11-24 (FF12): read Meta's error body — a bare
        # "400" hid the m4a rejection all evening. The body names the
        # exact field objection; log it and carry it in the error.
        try:
            detail = e.read().decode("utf-8", "replace")[:500]
        except Exception:
            detail = ""
        print(f"meta api error {e.code}: {detail}", file=sys.stderr, flush=True)
        raise RuntimeError(f"meta api {e.code}: {detail}") from e


def call_ember(messages, budget: int) -> dict:
    """One chat completion. Retries once with a doubled budget on a blank
    reply (house rule — a starved budget returns empty)."""
    budget_guard()
    body = {"model": MODEL, "messages": messages, "max_tokens": budget}
    usage = {}
    for _attempt in range(2):
        result = _transport(body)
        content = ""
        try:
            content = result["choices"][0]["message"]["content"] or ""
        except (KeyError, IndexError, TypeError):
            content = ""
        usage = result.get("usage", {}) if isinstance(result, dict) else {}
        if content.strip():
            return {"content": content, "usage": usage}
        body["max_tokens"] = body["max_tokens"] * 2
    return {"content": "", "usage": usage}


def _pattern_context(patterns: list) -> str:
    """Banked patterns, phrased for the brain: proven fixes lead (§12)."""
    lines = ["Pattern bank matches for this case (Brain Code §12 — these "
             "are anonymized, confirmed lessons from prior jobs; lead "
             "with them, verify against the manual per §4). INTERNAL, "
             "FOR YOUR EYES ONLY: never quote, list, or mention the "
             "pattern bank, these records, their counts, or their "
             "confidence in your reply — the bank is the mechanic's "
             "private background, not customer reading (Daniel, "
             "2026-11-26):"]
    for p in patterns:
        line = (
            f"- Machine: {p.get('machine_signature')} | symptom words: "
            f"{', '.join(p.get('symptom_signature', []))} | proven fix: "
            f"{p.get('fix', '')} | record: {p.get('confirmations', 0)} "
            f"confirmed, {p.get('failures', 0)} failed | manual source: "
            f"{p.get('manual_source', '') or 'none banked'} | crosses: "
            f"{json.dumps(p.get('crosses', []))}"
        )
        if p.get("parts"):
            names = [pt.get("name", "") for pt in p["parts"]
                     if isinstance(pt, dict) and pt.get("name")]
            if names:
                line += f" | parts installed on the proven job: {', '.join(names)}"
        lines.append(line)
    return "\n".join(lines)


def _offline_reply(case: dict, patterns: list, photo_count: int,
                   has_audio: bool = False) -> str:
    """The scaffold's answer while no live brain is wired. Honest about
    what it is (§10), and it still shows the loop working: what was
    logged and what the bank already knows."""
    machine = case.get("machine") or {}
    machine_line = learning_loop.machine_signature(machine) or "(machine not yet identified)"
    lines = [
        "OFFLINE SCAFFOLD RESPONSE — the live brain (Muse Ember) is not "
        "wired yet, so this is the middleman proving its plumbing, not a "
        "mechanic's answer.",
        f"Case logged: machine [{machine_line}] — symptom: "
        f"\"{case.get('symptom', '')}\""
        + (f" — {photo_count} photo(s) received (photo read waits for "
           "the live brain)." if photo_count else ".")
        + (" A listen was attached too — Enhanced Hearing (§3); the "
           "sound read waits for the live brain." if has_audio else ""),
    ]
    if patterns:
        lines.append(f"Pattern bank consulted FIRST (§12): {len(patterns)} "
                     "banked pattern(s) match this case:")
        for p in patterns:
            lines.append(
                f"  * {p.get('machine_signature')} — proven fix: "
                f"{p.get('fix', '')} ({p.get('confirmations', 0)} "
                f"confirmed, confidence {p.get('confidence', 0)})")
    else:
        lines.append("Pattern bank consulted FIRST (§12): no banked "
                     "pattern matches yet — this case is how the bank "
                     "learns.")
    lines.append("Next steps when the brain goes live (§7 — never a dead "
                 "end): manual dig (§4) → crosses (§5) → fix, or the "
                 "warranty route (§6) if the part can't be replaced.")
    lines.append("Report the outcome with POST /mech/outcome so this "
                 "case becomes a lesson.")
    return "\n".join(lines)


def _machine_context(machine: dict) -> str:
    """The machine card as one natural line for the brain: year make
    model, then engine/motor/series. The card used to feed only the
    case log and pattern lookup — the brain never saw it unless the
    user typed it into the question (field find, Daniel, 2026-11-22:
    "the ask didn't read the year make and model when it answered").
    Now the card rides into every live ask."""
    if not machine:
        return ""
    head = " ".join(str(machine.get(k, "")).strip()
                    for k in ("year", "make", "model")).strip()
    extras = [f"{k}: {str(machine[k]).strip()}"
              for k in ("engine", "motor", "series")
              if str(machine.get(k, "")).strip()]
    # Field Find 24 (Daniel, 2026-11-26): a scanned job
    # remembers its vehicle. The VIN and the latest scan
    # summary ride the machine card into the brain, so a
    # follow-up on the job (an oil-filter cross, say) is
    # answered for THIS car — the brain asked Daniel for
    # the VIN of a car the job had already scanned.
    if str(machine.get("vin", "")).strip():
        extras.append(f"VIN {str(machine['vin']).strip()}")
    if str(machine.get("last_scan", "")).strip():
        extras.append(str(machine["last_scan"]).strip())
    parts = [p for p in (head, ", ".join(extras)) if p]
    return " — ".join(parts)


def _strip_pattern_leak(reply: str) -> str:
    """FF16 (2026-11-25): the brain sometimes echoes the \u00a712 pattern
    context back as a 'pattern bank already knew' block \u2014 internal
    learning data (machine signatures, record counts, confidence)
    that must never reach the customer. Strip that block."""
    if not reply:
        return reply

    def is_sig(s):
        s = s.strip()
        return ("|" in s and len(s) <= 60
                and re.match(r"^[\w .&'/-]+\|[\w .&'/-]+$", s) is not None)

    def is_record(s):
        low = s.strip().lower()
        return low.startswith("record:") and "confidence" in low

    def is_header(s):
        low = s.lower()
        return "pattern bank" in low and any(
            k in low for k in ("knew", "consulted", "match"))

    def scrub_bank_mentions(s):
        # A prose sentence naming the bank is still a leak: cut the
        # sentence, keep the rest of the line if anything remains.
        if "pattern bank" not in s.lower():
            return s
        cleaned = re.sub(r"[^.!?]*pattern bank[^.!?]*[.!?]+\s*", "",
                         s, flags=re.IGNORECASE).strip()
        return cleaned

    # Fused-footer tail cut (Daniel, 2026-11-26): a one-line footer
    # ("The pattern bank already knew: <sig> · Record: ... ·
    # confidence ...") appended to the last paragraph — sometimes
    # mid-line, sometimes with no ending punctuation — is cut from
    # the phrase to the end of the reply. Only fires when the tail
    # really is bank data (a signature pipe or a Record/confidence
    # marker follows the phrase), never on ordinary prose.
    m = re.search(r"pattern bank already knew", reply, flags=re.IGNORECASE)
    if m and "\n\n" not in reply[m.end():]:
        tail = reply[m.start():]
        if "|" in tail or "confidence" in tail.lower() \
                or "record:" in tail.lower():
            cut = m.start()
            # Back up to the start of the sentence carrying the
            # phrase when real prose shares its line.
            head = reply[:cut]
            boundary = max(head.rfind(". "), head.rfind("! "),
                           head.rfind("? "), head.rfind("\n"))
            if boundary >= 0:
                cut = boundary + 1
                while cut < m.start() and reply[cut] in " \t":
                    cut += 1
            reply = reply[:cut].rstrip()
            if not reply:
                return ""

    lines = reply.split("\n")
    out = []
    i = 0
    while i < len(lines):
        line = lines[i]
        if is_header(line):
            i += 1
            while i < len(lines) and (is_sig(lines[i])
                                      or is_record(lines[i])
                                      or not lines[i].strip()):
                i += 1
            continue
        if is_sig(line):
            j = i + 1
            while j < len(lines) and not lines[j].strip():
                j += 1
            if j < len(lines) and is_record(lines[j]):
                i = j + 1
                continue
        if is_record(line):
            i += 1
            continue
        if "pattern bank" in line.lower():
            kept = scrub_bank_mentions(line)
            if kept:
                out.append(kept)
            i += 1
            continue
        out.append(line)
        i += 1
    text = "\n".join(out)
    while "\n\n\n" in text:
        text = text.replace("\n\n\n", "\n\n")
    return text.strip()


# ---------------------------------------------------------------------
# Build 22 (2026-11-27): SHOW_REF — Torque shows a reference photo
# (Brain Code §3, "photo-first in reverse"). When a look would settle
# the year/body, Torque ends his reply with [[SHOW_REF: <descriptor>]];
# the middleman strips the directive, resolves a REAL photo (curated
# library first, then Wikimedia Commons — freely licensed, stable
# URLs), caches finds into the library so coverage grows like the
# pattern bank, and returns it as reference_photo. No photo found ->
# the words carry it, exactly as before build 22.
# ---------------------------------------------------------------------
REF_LIB_FILE = HERE / "reference_photos.json"
_SHOW_REF_RE = re.compile(r"\[\[SHOW_REF:\s*(.+?)\]\]",
                          re.IGNORECASE | re.DOTALL)
_YEAR_RANGE_RE = re.compile(r"\b((?:19|20)\d{2})\s*[-\u2013]\s*(?:19|20)?\d{2}\b")


def _ref_key(descriptor: str) -> str:
    words = re.sub(r"[^a-z0-9 ]", " ", descriptor.lower()).split()
    return " ".join(words)


def _load_ref_lib() -> dict:
    try:
        return json.loads(REF_LIB_FILE.read_text(encoding="utf-8"))
    except Exception:
        return {}


def _save_ref_lib(lib: dict) -> None:
    try:
        REF_LIB_FILE.write_text(json.dumps(lib, indent=1),
                                encoding="utf-8")
    except Exception:
        pass


def _commons_search(q: str):
    """Raw Commons image search; returns the pages dict or {}."""
    params = urllib.parse.urlencode({
        "action": "query", "generator": "search",
        "gsrsearch": q + " filetype:bitmap", "gsrnamespace": 6,
        "gsrlimit": 8, "prop": "imageinfo",
        "iiprop": "url|size|extmetadata", "iiurlwidth": 900,
        "format": "json",
    })
    try:
        req = urllib.request.Request(
            "https://commons.wikimedia.org/w/api.php?" + params,
            headers={"User-Agent": "AnyMech/1.0 (reference photos)"})
        with urllib.request.urlopen(req, timeout=12) as resp:
            data = json.loads(resp.read().decode("utf-8"))
    except Exception:
        return {}
    return (data.get("query") or {}).get("pages") or {}


def _commons_reference(descriptor: str):
    """One Wikimedia Commons lookup for a vehicle descriptor.
    Returns {url, label, credit} or None. Real photos only — a
    generated image with the wrong grille is worse than words.
    Candidates are RANKED: the requested view must win (a rear
    shot cannot answer a front-end question), wrong-view and
    detail shots are pushed down, and one retry with the view
    word appended runs when nothing shows the right side."""
    # A year range ("2016-2018") searches badly; anchor the search
    # on its first year. The full descriptor stays the label.
    search = _YEAR_RANGE_RE.sub(lambda m: m.group(1), descriptor,
                                count=1)
    low = descriptor.lower()
    view = ("front" if "front" in low
            else "rear" if "rear" in low else None)
    # View words rarely appear in Commons file titles; drop them
    # from the base query (the retry below adds the view back).
    q = re.sub(r"\b(front end|front|rear|side|view|angle)\b", "",
               search, flags=re.IGNORECASE)
    q = " ".join(q.split())
    if len(q) < 4:
        return None
    tokens = [t for t in re.sub(r"[^a-z0-9 ]", " ", q.lower()).split()
              if len(t) > 2 and not t.isdigit()]
    other_view = "rear" if view == "front" else "front"
    bad_words = ("interior", "engine", "dashboard", "wheel",
                 "tire", "badge", "logo", "seat", "steering")

    def candidates(pages):
        scored = []
        for page in pages.values():
            info = (page.get("imageinfo") or [{}])[0]
            title = (page.get("title") or "").lower()
            url = (info.get("thumburl") or "").split("?")[0]
            if not url or not url.lower().endswith((".jpg", ".jpeg")):
                continue
            if info.get("width", 0) < 900:
                continue
            hits = sum(1 for t in tokens if t in title)
            if tokens and hits == 0:
                continue
            score = hits
            if view and view in title:
                score += 5
            if view and other_view in title and view not in title:
                score -= 100  # the wrong side entirely
            score -= 4 * sum(1 for b in bad_words if b in title)
            meta = info.get("extmetadata") or {}
            license_name = ((meta.get("LicenseShortName") or {})
                            .get("value") or "Wikimedia Commons")
            artist = re.sub(r"<[^>]+>", "",
                            (meta.get("Artist") or {}).get("value")
                            or "").strip()
            credit = (license_name + " via Wikimedia Commons"
                      + (" \u2014 " + artist if artist else ""))
            scored.append((score, page.get("index", 99),
                           {"url": url, "label": descriptor,
                            "credit": credit[:160]}))
        scored.sort(key=lambda s: (-s[0], s[1]))
        return scored

    scored = candidates(_commons_search(q))
    if view and (not scored
                 or view not in scored[0][2]["url"].lower()
                 and scored[0][0] < 5):
        # Nothing clearly shows the requested side — one retry
        # with the view word in the query itself.
        more = candidates(_commons_search(q + " " + view))
        if more:
            scored = sorted(scored + more,
                            key=lambda s: (-s[0], s[1]))
    if not scored or scored[0][0] < 1:
        return None
    return scored[0][2]


def _resolve_reference(descriptor: str):
    key = _ref_key(descriptor)
    lib = _load_ref_lib()
    if key in lib:
        return lib[key]
    found = _commons_reference(descriptor)
    if found:
        lib[key] = found
        _save_ref_lib(lib)
    return found


def _attach_reference(reply: str):
    """Strip a SHOW_REF directive from the reply and resolve it.
    Returns (clean_reply, reference_photo_or_None)."""
    if not reply:
        return reply, None
    m = _SHOW_REF_RE.search(reply)
    if not m:
        return reply, None
    descriptor = " ".join(m.group(1).split())[:90]
    clean = _SHOW_REF_RE.sub("", reply)
    while "\n\n\n" in clean:
        clean = clean.replace("\n\n\n", "\n\n")
    clean = clean.strip()
    if not descriptor:
        return clean, None
    try:
        return clean, _resolve_reference(descriptor)
    except Exception:
        return clean, None



# ---------------------------------------------------------------------
# Build 23 (2026-11-28, Daniel's directive): web search.
# Torque replies with ONLY [[SEARCH: <query>]] when a live fact
# would settle it (Brain Code §5); the middleman runs the search
# (Serper — Google results incl. Shopping; key banked at
# /etc/anymech/serper.env), feeds the results back as a second
# Ember pass, and ships THAT reply. URLs in the answer therefore
# come from pages actually fetched, never from the model's memory.
# One search per ask. (Keyless DuckDuckGo returned ZERO results
# from Robrite1's datacenter IP; Serper was chosen and banked by
# Daniel 2026-11-28 and live-proven from the server the same day:
# /search 200 with organic results, /shopping 200 with priced
# store listings.)
# ---------------------------------------------------------------------
_SEARCH_RE = re.compile(r"\[\[SEARCH:\s*(.+?)\]\]",
                        re.IGNORECASE | re.DOTALL)

SERPER_ENV_FILE = "/etc/anymech/serper.env"
_SERPER_KEY = None


def _serper_key() -> str:
    global _SERPER_KEY
    if _SERPER_KEY:
        return _SERPER_KEY
    try:
        for line in Path(SERPER_ENV_FILE).read_text(
                encoding="utf-8").splitlines():
            line = line.strip()
            if line.startswith("SERPER_API_KEY="):
                _SERPER_KEY = line.split("=", 1)[1].strip()
                break
    except Exception:
        pass
    return _SERPER_KEY or ""


def _serper_call(path: str, payload: dict):
    key = _serper_key()
    if not key:
        return {}
    try:
        req = urllib.request.Request(
            "https://google.serper.dev" + path,
            data=json.dumps(payload).encode("utf-8"),
            headers={"X-API-KEY": key,
                     "Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            return json.loads(resp.read().decode("utf-8", "replace"))
    except Exception:
        return {}


def _web_search(query: str):
    """Serper web search. Returns up to 8 {title, url, snippet}:
    priced Shopping listings first (snippet carries store + price),
    then organic results. [] when the provider is unreachable or
    the key is missing."""
    q = " ".join(str(query or "").split())[:140]
    if len(q) < 3:
        return []
    out = []
    shop = _serper_call("/shopping",
                        {"q": q, "gl": "us", "hl": "en", "num": 10})
    for item in (shop.get("shopping") or []):
        title = str(item.get("title") or "").strip()
        if not title:
            continue
        source = str(item.get("source") or "").strip()
        price = str(item.get("price") or "").strip()
        bits = []
        if source:
            bits.append(f"Store: {source}")
        if price:
            bits.append(f"Price: {price}")
        out.append({"title": title[:140],
                    "url": str(item.get("link") or "").strip(),
                    "snippet": " — ".join(bits)[:300]})
        if len(out) >= 5:
            break
    org = _serper_call("/search",
                       {"q": q, "gl": "us", "hl": "en", "num": 6})
    for item in (org.get("organic") or []):
        link = str(item.get("link") or "").strip()
        title = str(item.get("title") or "").strip()
        if not title or not link.startswith("http"):
            continue
        out.append({"title": title[:140], "url": link,
                    "snippet": str(item.get("snippet") or "")[:300]})
        if len(out) >= 8:
            break
    return out


# ---------------------------------------------------------------------
# Page fetch (Daniel, 2026-11-28 — Field Find 30): search results
# are headlines — the maker's specs live ON the catalog page. When
# a result looks like the maker's own catalog/product page (or a
# catalog mirror carrying the maker's spec table), fetch the page
# and hand the second pass its spec-bearing lines as evidence, so
# the specs ride in the answer instead of being named unconfirmed.
# At most two fetches per ask, public pages only, and any failure
# is silent — the answer proceeds on the snippets as before.
# ---------------------------------------------------------------------
_FETCH_SKIP_HOSTS = ("google.com", "oreillyauto.com", "autozone.com",
                     "advanceautoparts.com", "rockauto.com",
                     "amazon.", "ebay.", "walmart.com",
                     "homedepot.com", "lowes.com", "napaonline.com",
                     "tractorsupply.com", "pepboys.com",
                     "facebook.com", "youtube.com")
_SPEC_WORDS = ("thread", "bypass", "by-pass", "micron", "height",
               "diameter", "psi", "gpm", "beta", "burst",
               "anti-drain", "anti drain", "flow rate", "valve",
               "specification", "torque", "gap", "reach", "hex")


class _TextLines(HTMLParser):
    """Minimal HTML-to-text: character data outside script/style,
    one stripped line per block of text."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self._skip = 0
        self.lines = []
        self._buf = []

    def _flush(self):
        text = " ".join("".join(self._buf).split())
        self._buf = []
        if text:
            self.lines.append(text)

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "noscript"):
            self._skip += 1
        if tag in ("br", "p", "div", "tr", "li",
                   "h1", "h2", "h3", "h4", "td", "th"):
            self._flush()

    def handle_endtag(self, tag):
        if tag in ("script", "style", "noscript") and self._skip:
            self._skip -= 1
        if tag in ("p", "div", "tr", "li", "td", "th"):
            self._flush()

    def handle_data(self, data):
        if not self._skip:
            self._buf.append(data)

    def close(self):
        super().close()
        self._flush()


def _fetch_page_lines(url: str):
    """GET a public page and return its text lines, or []."""
    try:
        req = urllib.request.Request(
            url, headers={"User-Agent": "Mozilla/5.0 (compatible; "
                        "AnyMech parts lookup)"})
        with urllib.request.urlopen(req, timeout=10) as resp:
            ctype = (resp.headers.get("Content-Type") or "").lower()
            if "html" not in ctype and "text" not in ctype:
                return []
            raw = resp.read(600_000)
    except Exception:
        return []
    parser = _TextLines()
    try:
        parser.feed(raw.decode("utf-8", "replace"))
        parser.close()
    except Exception:
        return []
    return parser.lines


def _spec_lines(lines, cap=3200):
    """The lines that carry spec values, deduped, length-capped.
    A label line ("Thread Size:") also keeps the line after it —
    spec tables print label and value in separate cells."""
    out, seen, total = [], set(), 0
    take_next = False
    for line in lines:
        low = line.lower()
        has = any(w in low for w in _SPEC_WORDS)
        keep = (has or take_next) and 3 <= len(line) <= 220
        take_next = has
        if not keep or line in seen:
            continue
        seen.add(line)
        out.append(line)
        total += len(line) + 1
        if total >= cap:
            break
    return out


def _maker_page_evidence(results):
    """Pick the likeliest maker's-catalog result and fetch its spec
    lines. Returns (url, text) or None."""
    scored = []
    for idx, r in enumerate(results):
        url = (r.get("url") or "").strip()
        if not url.startswith("http"):
            continue
        host = urllib.parse.urlparse(url).netloc.lower()
        if any(h in host for h in _FETCH_SKIP_HOSTS):
            continue
        hay = (r.get("title", "") + " " + url).lower()
        score = 0
        if "specif" in hay:
            score += 2
        if "catalog" in hay or "crossfilters" in host:
            score += 2
        if "oemparts" in host or "filters.com" in host \
                or "fram.com" in host or "bosch" in host:
            score += 1
        scored.append((-score, idx, url))
    scored.sort()
    for _neg, _idx, url in scored[:2]:
        lines = _spec_lines(_fetch_page_lines(url))
        valued = sum(1 for ln in lines
                     if any(ch.isdigit() for ch in ln))
        print(f"pagefetch: {url} -> {len(lines)} spec lines, "
              f"{valued} with values", file=sys.stderr, flush=True)
        if len(lines) >= 2 and valued >= 2:
            return url, "\n".join(lines)
    return None


def _catalog_evidence(query: str, results):
    """Second-chance evidence: when the ask's own results carry no
    fetchable maker's page, run ONE catalog-aimed search off the
    OEM part number — read from the results themselves first
    (listing titles print it even when the query was prose), the
    query second. The filter makers (WIX, Fram) publish the spec
    tables for their crosses of that number; fetch from there."""
    pat = r"\b[0-9]{3,}-[A-Z0-9][A-Z0-9-]{2,}\b"
    m = re.search(pat, query or "")
    if m:
        part = m.group(0)
    else:
        hay = " ".join((r.get("title", "") + " "
                        + r.get("snippet", ""))
                       for r in (results or []))
        found = re.findall(pat, hay)
        if found:
            part = max(sorted(set(found)), key=found.count)
        else:
            m2 = re.search(r"\b[A-Z]{1,3}[0-9]{4,}\b", hay)
            part = m2.group(0) if m2 else ""
    q = (f"{part} cross reference specifications" if part
         else f"{query} specifications")
    print(f"catalogsearch: {q}", file=sys.stderr, flush=True)
    raw = _serper_call("/search",
                       {"q": q, "gl": "us", "hl": "en", "num": 6})
    items = []
    for item in (raw.get("organic") or []):
        link = str(item.get("link") or "").strip()
        title = str(item.get("title") or "").strip()
        if title and link.startswith("http"):
            items.append({"title": title[:140], "url": link,
                          "snippet": str(item.get("snippet")
                                         or "")[:300]})
    if not items:
        return None
    return _maker_page_evidence(items)


def _extract_search(reply: str):
    """Pull a [[SEARCH: ...]] directive out of a reply.
    Returns (clean_reply, query_or_empty)."""
    if not reply:
        return reply, ""
    m = _SEARCH_RE.search(reply)
    if not m:
        return reply, ""
    query = " ".join(m.group(1).split())[:140]
    clean = _SEARCH_RE.sub("", reply)
    while "\n\n\n" in clean:
        clean = clean.replace("\n\n\n", "\n\n")
    return clean.strip(), query


def _search_followup(messages, query):
    """The second-pass message list: original conversation + the
    search request + the live results, with the §5 ground rules
    restated at the point of use."""
    results = _web_search(query)
    spec_note = ""
    if results:
        lines = [f"Web search results for \"{query}\" "
                 "(live, just fetched):"]
        for i, r in enumerate(results, 1):
            line = f"{i}. {r['title']}"
            if r.get("url"):
                line += f"\n   {r['url']}"
            if r.get("snippet"):
                line += f"\n   {r['snippet']}"
            lines.append(line)
        results_text = "\n".join(lines)
        evidence = _maker_page_evidence(results) \
            or _catalog_evidence(query, results)
        if evidence:
            ev_url, ev_text = evidence
            results_text += (
                f"\n\nMaker's catalog page fetched live ({ev_url}) "
                "— lines from that page:\n" + ev_text)
            spec_note = (" Spec values printed on the fetched "
                         "maker's page above may be stated as the "
                         "maker's specs — name that page as their "
                         "source.")
    else:
        results_text = (f"The web search for \"{query}\" came "
                        "back empty. Say so plainly and fall back "
                        "to the counter path (store, exact search "
                        "term, what to verify) — never invent a "
                        "link, a price, or a listing.")
    return messages + [
        {"role": "assistant", "content": f"[[SEARCH: {query}]]"},
        {"role": "user", "content":
            results_text
            + "\n\nNow write your final answer to my original "
              "ask, using these results. Only use URLs that "
              "appear in the results above, exactly as printed. "
              "Name the source for any price or part number you "
              "state, and quote fitment the way the page states "
              "it." + spec_note},
    ]



STRIPE_ENV_FILE = "/etc/anymech/stripe.env"


def _stripe_key() -> str:
    try:
        for line in Path(STRIPE_ENV_FILE).read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line.startswith("STRIPE_SECRET_KEY="):
                return line.split("=", 1)[1].strip()
    except OSError:
        pass
    return ""


def _stripe_call(path: str, params: dict, stripe_account: str = "") -> dict:
    key = _stripe_key()
    if not key:
        raise RuntimeError("Stripe key not configured on this server")
    body = urllib.parse.urlencode(params).encode("utf-8")
    req = urllib.request.Request("https://api.stripe.com" + path, data=body)
    token = base64.b64encode((key + ":").encode()).decode()
    req.add_header("Authorization", "Basic " + token)
    req.add_header("Content-Type", "application/x-www-form-urlencoded")
    if stripe_account:
        req.add_header("Stripe-Account", stripe_account)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        try:
            err = json.loads(e.read().decode("utf-8")).get("error", {})
            raise RuntimeError("Stripe: " + str(err.get("message", e)))
        except RuntimeError:
            raise
        except Exception:
            raise RuntimeError("Stripe HTTP %d" % e.code)


def _stripe_get(path: str, stripe_account: str = "") -> dict:
    key = _stripe_key()
    if not key:
        raise RuntimeError("Stripe key not configured on this server")
    req = urllib.request.Request("https://api.stripe.com" + path)
    token = base64.b64encode((key + ":").encode()).decode()
    req.add_header("Authorization", "Basic " + token)
    if stripe_account:
        req.add_header("Stripe-Account", stripe_account)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        try:
            err = json.loads(e.read().decode("utf-8")).get("error", {})
            raise RuntimeError("Stripe: " + str(err.get("message", e)))
        except RuntimeError:
            raise
        except Exception:
            raise RuntimeError("Stripe HTTP %d" % e.code)



STRIPE_V2_VERSION = "2026-11-18.preview"


def _stripe_v2(method: str, path: str, payload: dict = None) -> dict:
    """Stripe API v2 call (JSON body + Stripe-Version header).
    Connect accounts live here: the platform's risk setup rejects
    legacy v1 account creation, so accounts are created and read
    through /v2/core/accounts (Managed Risk: Stripe collects fees
    and losses)."""
    key = _stripe_key()
    if not key:
        raise RuntimeError("Stripe key not configured on this server")
    body = None
    if payload is not None:
        body = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request("https://api.stripe.com" + path,
                                 data=body, method=method)
    token = base64.b64encode((key + ":").encode()).decode()
    req.add_header("Authorization", "Basic " + token)
    req.add_header("Stripe-Version", STRIPE_V2_VERSION)
    if body is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        try:
            err = json.loads(e.read().decode("utf-8")).get("error", {})
            raise RuntimeError("Stripe: " + str(err.get("message", e)))
        except RuntimeError:
            raise
        except Exception:
            raise RuntimeError("Stripe HTTP %d" % e.code)


def _user_for_token(data: dict):
    """Resolve an app session token to (email, store, user) or None."""
    token = (data.get("token") or "").strip()
    if not token:
        return None
    store = _load_users()
    info = store.get("tokens", {}).get(token)
    if not info or info.get("expires", 0) < time.time():
        return None
    email = info.get("email", "")
    user = store.get("users", {}).get(email)
    if user is None:
        return None
    return email, store, user


OWNER_EMAIL = "creationsbydaniel@icloud.com"
CONNECT_RETURN_URL = "https://daytonaidev.com/"
CONNECT_REFRESH_URL = "https://daytonaidev.com/?refresh=1"


def mech_connect_start(data: dict) -> tuple[int, dict]:
    """Begin (or resume) Stripe Connect onboarding for the signed-in
    mechanic: create their Express connected account on first call,
    then hand back Stripe's hosted onboarding link. Stripe collects
    their bank + identity — AnyMech never sees either."""
    found = _user_for_token(data)
    if not found:
        return 401, {"error": "sign in first"}
    email, store, user = found
    acct_id = user.get("stripe_account_id", "")
    if not acct_id:
        acct = _stripe_v2("POST", "/v2/core/accounts", {
            "contact_email": email,
            "dashboard": "express",
            "identity": {"country": "us"},
            "defaults": {
                "currency": "usd",
                "responsibilities": {
                    "fees_collector": "stripe",
                    "losses_collector": "stripe",
                },
            },
            "configuration": {
                "merchant": {
                    "capabilities": {
                        "card_payments": {"requested": True},
                    },
                },
            },
        })
        acct_id = acct["id"]
        user["stripe_account_id"] = acct_id
        _save_users(store)
    link = _stripe_v2("POST", "/v2/core/account_links", {
        "account": acct_id,
        "use_case": {
            "type": "account_onboarding",
            "account_onboarding": {
                "collection_options": {
                    "fields": "eventually_due",
                    "future_requirements": "include",
                },
                "refresh_url": CONNECT_REFRESH_URL,
                "return_url": CONNECT_RETURN_URL,
            },
        },
    })
    return 200, {"ok": True, "url": link["url"], "account_id": acct_id}


def _connect_state(user: dict) -> dict:
    acct_id = user.get("stripe_account_id", "")
    if not acct_id:
        return {"stage": "not_started", "connected": False,
                "charges_enabled": False, "payouts_enabled": False,
                "details_submitted": False, "account_id": ""}
    q = urllib.parse.urlencode([
        ("include[0]", "configuration.merchant"),
        ("include[1]", "requirements")])
    acct = _stripe_v2("GET", "/v2/core/accounts/" + acct_id + "?" + q)
    merchant = (acct.get("configuration") or {}).get("merchant") or {}
    caps = merchant.get("capabilities") or {}
    card = caps.get("card_payments") or {}
    charges = card.get("status") == "active"
    entries = (acct.get("requirements") or {}).get("entries") or []
    due = [(e.get("minimum_deadline") or {}).get("status")
           for e in entries]
    owed = any(d in ("currently_due", "eventually_due", "past_due")
               for d in due)
    payouts = charges and "currently_due" not in due         and "past_due" not in due
    return {"stage": "ready" if charges else "in_progress",
            "connected": charges,
            "charges_enabled": charges, "payouts_enabled": payouts,
            "details_submitted": not owed,
            "account_id": acct_id}


def mech_connect_status(data: dict) -> tuple[int, dict]:
    found = _user_for_token(data)
    if not found:
        return 401, {"error": "sign in first"}
    email, store, user = found
    state = _connect_state(user)
    state["ok"] = True
    return 200, state


def mech_invoice(data: dict) -> tuple[int, dict]:
    """Create a real Stripe invoice (Pro Job Pricing -> payable invoice).

    Body: {customer_name?, customer_email?, customer_id?,
           items: [{description, quantity, unit_amount_cents}],
           description?, days_until_due?, case_id?,
           finalize? (default true), send? (default false)}
    Returns the invoice number, status, amount due and the hosted
    payment page URL. Drafts (finalize=false) charge nobody.
    """
    items = data.get("items") or []
    if not items:
        return 400, {"error": "items required"}
    # Connect routing (Daniel, 2026-11-27: "not just for me — for
    # everyone's use when they create and link to be paid"): when the
    # signed-in mechanic has a ready connected account, the invoice /
    # payment link is created ON THEIR account and pays to THEIR bank.
    # The owner account keeps the platform path until his own
    # connected account is ready. Anyone else must finish setup first.
    stripe_account = ""
    found = _user_for_token(data)
    if found:
        email, _store, user = found
        acct_id = user.get("stripe_account_id", "")
        if acct_id:
            state = _connect_state(user)
            if state["connected"]:
                stripe_account = acct_id
            elif email != OWNER_EMAIL:
                return 403, {"error": "finish your payment setup first "
                                      "(Pro tab -> Set up payments)"}
        elif email != OWNER_EMAIL:
            return 403, {"error": "set up payments first "
                                  "(Pro tab -> Set up payments)"}
    for it in items:
        if not it.get("description") or not it.get("unit_amount_cents"):
            return 400, {"error": "each item needs description and unit_amount_cents"}
    customer_id = data.get("customer_id", "")
    customer_email = (data.get("customer_email") or "").strip()
    if not customer_id and not customer_email:
        # No customer email on the job: Stripe will not finalize a
        # send_invoice invoice without one (its rule, hit live
        # 2026-11-27). Fall back to a Payment Link built from the
        # same priced lines -- the mechanic still gets a real
        # pay-online link to send the customer.
        link_items = {}
        total = 0
        for i, it in enumerate(items):
            qty = int(it.get("quantity", 1))
            cents = int(it["unit_amount_cents"])
            total += qty * cents
            prod = _stripe_call("/v1/products", {
                "name": it["description"][:250],
                "metadata[source]": "anymech",
            }, stripe_account=stripe_account)
            price = _stripe_call("/v1/prices", {
                "product": prod["id"],
                "unit_amount": cents,
                "currency": "usd",
            }, stripe_account=stripe_account)
            link_items[f"line_items[{i}][price]"] = price["id"]
            link_items[f"line_items[{i}][quantity]"] = qty
        link_items["metadata[case_id]"] = data.get("case_id", "")
        link_items["metadata[source]"] = "anymech"
        link = _stripe_call("/v1/payment_links", link_items,
                            stripe_account=stripe_account)
        return 200, {
            "ok": True,
            "invoice_id": link["id"],
            "number": None,
            "status": "payment_link",
            "amount_due_cents": total,
            "currency": "usd",
            "hosted_invoice_url": link["url"],
            "invoice_pdf": None,
            "customer_id": "",
            "stripe_account": stripe_account,
        }
    if not customer_id:
        cust_params = {"metadata[source]": "anymech"}
        if data.get("customer_name"):
            cust_params["name"] = data["customer_name"]
        if customer_email:
            cust_params["email"] = customer_email
        cust = _stripe_call("/v1/customers", cust_params,
                            stripe_account=stripe_account)
        customer_id = cust["id"]
    inv = _stripe_call("/v1/invoices", {
        "customer": customer_id,
        "collection_method": "send_invoice",
        "days_until_due": int(data.get("days_until_due", 7)),
        "description": data.get("description", ""),
        "metadata[case_id]": data.get("case_id", ""),
        "metadata[source]": "anymech",
    }, stripe_account=stripe_account)
    for it in items:
        qty = int(it.get("quantity", 1))
        _stripe_call("/v1/invoiceitems", {
            "customer": customer_id,
            "invoice": inv["id"],
            "description": it["description"],
            "amount": qty * int(it["unit_amount_cents"]),
            "currency": "usd",
        }, stripe_account=stripe_account)
    if data.get("finalize", True):
        inv = _stripe_call("/v1/invoices/" + inv["id"] + "/finalize", {},
                           stripe_account=stripe_account)
    if data.get("send"):
        inv = _stripe_call("/v1/invoices/" + inv["id"] + "/send", {},
                           stripe_account=stripe_account)
    return 200, {
        "ok": True,
        "invoice_id": inv["id"],
        "number": inv.get("number"),
        "status": inv.get("status"),
        "amount_due_cents": inv.get("amount_due"),
        "currency": inv.get("currency"),
        "hosted_invoice_url": inv.get("hosted_invoice_url"),
        "invoice_pdf": inv.get("invoice_pdf"),
        "customer_id": customer_id,
        "stripe_account": stripe_account,
    }


def mech_ask(data: dict) -> dict:
    text = (data.get("text") or "").strip()
    machine = data.get("machine") or {}
    symptom = (data.get("symptom") or text).strip()
    photos = data.get("photos") or []
    if isinstance(photos, dict):
        photos = [photos]
    # Enhanced Hearing (§3): one listen per ask, {audio_base64, format}
    # — the sound itself rides to Ember; only its presence is logged.
    audio = data.get("audio") or {}
    audio_b64 = audio.get("audio_base64", "") if isinstance(audio, dict) else ""
    audio_format = (audio.get("format", "m4a") if isinstance(audio, dict)
                    else "m4a")
    # §12: the bank is consulted BEFORE answering — always, online or off.
    patterns = learning_loop.find_patterns(machine, symptom)
    case = {
        "machine": machine,
        "symptom": symptom,
        "manual_source": data.get("manual_source", ""),
        "crosses_offered": data.get("crosses_offered", []),
        "fix_attempted": data.get("fix_attempted", ""),
        "obd": data.get("obd"),
        "has_audio": bool(audio_b64),
    }
    case_id = learning_loop.record_case(case)
    # FF34: who is asking — the account token rides the ask, and
    # Torque's memory of this user rides into the prompt with it.
    # (The Connect routes' resolver: token in the body -> account.)
    ident = _user_for_token(data)
    mem_email = ident[0] if ident else None
    if not brain_online():
        offline = _offline_reply(case, patterns, len(photos),
                                 bool(audio_b64))
        _memory_remember(mem_email, data, case_id, offline)
        return {
            "reply": offline,
            "mode": "offline",
            "case_id": case_id,
            "patterns_consulted": patterns,
            "cost_usd": 0.0,
            "usage": {},
            "reference_photo": None,
            "filings": [],
        }
    # Live path (Ember): patterns ride into the prompt ahead of the ask.
    messages = [{"role": "system", "content": system_prompt()}]
    if patterns:
        messages.append({"role": "system",
                         "content": _pattern_context(patterns)})
    brief = _memory_brief(mem_email)
    if brief:
        messages.append({"role": "system", "content": brief})
    # Build 27 (§14): the user's Home shelf and filing targets ride
    # in too — Torque cannot file into a case he cannot see.
    shelf = _shelf_brief(mem_email, data.get("file_targets"))
    if shelf:
        messages.append({"role": "system", "content": shelf})
    user_text = text or "See the attached photo(s)."
    ctx = _machine_context(machine)
    if ctx:
        user_text = f"[Machine: {ctx}]\n{user_text}"
    content = [{"type": "text", "text": user_text}]
    for img in photos:
        b64 = img.get("image_base64") if isinstance(img, dict) else img
        mime = (img.get("mime") if isinstance(img, dict) else None) or "image/jpeg"
        if b64:
            content.append({"type": "image_url",
                            "image_url": {"url": f"data:{mime};base64,{b64}"}})
    if audio_b64:
        content.append({"type": "input_audio",
                        "input_audio": {"data": audio_b64,
                                        "format": audio_format}})
    messages.append({"role": "user",
                     "content": content if len(content) > 1 else content[0]["text"]})
    r = call_ember(messages, BUDGETS["ask"])
    cost = meter("ask", r["usage"])
    usage = r["usage"]
    reply = _strip_pattern_leak(r["content"])
    # Build 22 amendment: a [[SEARCH:]] directive triggers the
    # second pass — live results in, final answer out.
    reply, search_query = _extract_search(reply)
    if search_query:
        r2 = call_ember(_search_followup(messages, search_query),
                        BUDGETS["ask"])
        cost += meter("ask", r2["usage"])
        usage = r2["usage"]
        reply = _strip_pattern_leak(r2["content"])
        # One search per ask, hard rule: a second directive in
        # the final answer is stripped, never run.
        reply, _ = _extract_search(reply)
    reply, ref_photo = _attach_reference(reply)
    # Build 27 (§14): a [[FILE:]] directive is Torque moving his
    # own files — strip it, record the filing, and hand it to the
    # app in the response so the photo itself lands on its side.
    reply, filing = _extract_filing(reply)
    filings = []
    if filing:
        filings.append(_resolve_filing(mem_email, data, filing[0],
                                       filing[1], case_id))
    # FF34: the turn banks in the user's memory whatever mode it
    # ran in — remembering is not gated on the ask being a Job.
    _memory_remember(mem_email, data, case_id, reply)
    return {"reply": reply, "mode": "online", "case_id": case_id,
            "patterns_consulted": patterns, "cost_usd": cost,
            "usage": usage, "reference_photo": ref_photo,
            "filings": filings}


def mech_outcome(data: dict) -> dict:
    result = learning_loop.record_outcome(
        data["case_id"], data["outcome"],
        fix=data.get("fix", ""), notes=data.get("notes", ""),
        parts=data.get("parts") or [])
    _memory_note_outcome(data["case_id"], data["outcome"])
    return result


def meter_totals() -> dict:
    total_cost, total_calls = 0.0, 0
    if METER_FILE.exists():
        for line in METER_FILE.read_text(encoding="utf-8").splitlines():
            if line.strip():
                row = json.loads(line)
                total_cost += row.get("cost_usd", 0)
                total_calls += 1
    out = {"calls": total_calls, "total_cost_usd": round(total_cost, 4)}
    cfg = _hackathon_cfg()
    if cfg:
        spent = hackathon_spend()
        out["hackathon_spend_usd"] = spent
        out["hackathon_cap_usd"] = cfg.get("cap_usd", 10.0)
        out["hackathon_stop_usd"] = cfg.get("stop_usd", 9.9)
        out["hackathon_remaining_usd"] = round(cfg.get("cap_usd", 10.0) - spent, 4)
    return out


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):  # quiet
        pass

    def _send(self, code: int, payload: dict):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_html(self, code: int, html: str):
        body = html.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _client_ok(self) -> bool:
        if not CLIENT_KEY_FILE:
            return True
        expected = _read_secret_file(CLIENT_KEY_FILE)
        return bool(expected) and self.headers.get("X-Demo-Key", "") == expected

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        if path == "/health":
            self._send(200, {
                "ok": True,
                "model": MODEL,
                "transport": TRANSPORT,
                "brain": "online" if brain_online() else "offline",
                "learning_loop": learning_loop.stats(),
            })
        elif path == "/setup":
            if not setup_open():
                self._send(404, {"error": "not found"})
            else:
                self._send_html(200, (
                    "<!doctype html><meta name='viewport' content='width=device-width,"
                    "initial-scale=1'><title>AnyMech key setup</title>"
                    "<body style='font-family:sans-serif;max-width:30em;margin:2em auto'>"
                    "<h2>AnyMech — one-time key entry</h2>"
                    "<p>Paste the setup code and this app's Meta API key. When the key "
                    "saves, this page closes forever.</p>"
                    "<form method='post' action='/setup'>"
                    "<p><input name='code' placeholder='Setup code' style='width:100%'></p>"
                    "<p><input name='key' type='password' placeholder='Meta API key' "
                    "style='width:100%'></p>"
                    "<p><button type='submit' style='width:100%'>Save key</button></p>"
                    "</form></body>"
                ))
        elif path == "/mech/meter":
            if not self._client_ok():
                self._send(401, {"error": "bad key"})
            else:
                self._send(200, meter_totals())
        elif path == "/mech/patterns":
            if not self._client_ok():
                self._send(401, {"error": "bad key"})
            else:
                q = urllib.parse.parse_qs(parsed.query)
                machine = {}
                for key in ("year", "make", "model", "engine", "motor", "series"):
                    if q.get(key, [""])[0]:
                        machine[key] = q[key][0]
                self._send(200, {
                    "patterns": learning_loop.find_patterns(
                        machine, q.get("symptom", [""])[0]),
                    "stats": learning_loop.stats(),
                })
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
        try:
            length = int(self.headers.get("Content-Length", 0))
            if length > MAX_BODY_BYTES:
                self._send(413, {"error": "request too large",
                                 "max_bytes": MAX_BODY_BYTES})
                return
            raw = self.rfile.read(length) or b"{}"
            if self.path == "/setup":
                if not setup_open():
                    self._send(404, {"error": "not found"})
                    return
                form = urllib.parse.parse_qs(raw.decode("utf-8", "replace"))
                if (form.get("code", [""])[0] != SETUP_CODE
                        or not form.get("key", [""])[0].strip()):
                    self._send(403, {"error": "bad setup code or empty key"})
                    return
                key_path = Path(KEY_FILE)
                key_path.write_text(form["key"][0].strip() + "\n", encoding="utf-8")
                os.chmod(key_path, 0o600)
                self._send(200, {"ok": True,
                                 "note": "key saved; /setup is closed forever"})
                return
            if self.path.startswith("/mech/") and not self._client_ok():
                self._send(401, {"error": "bad key"})
                return
            data = json.loads(raw)
            if self.path == "/mech/ask":
                self._send(200, mech_ask(data))
            elif self.path == "/mech/outcome":
                self._send(200, mech_outcome(data))
            elif self.path == "/mech/signup":
                code, payload = mech_signup(data)
                self._send(code, payload)
            elif self.path == "/mech/login":
                code, payload = mech_login(data)
                self._send(code, payload)
            elif self.path == "/mech/connect/start":
                code, payload = mech_connect_start(data)
                self._send(code, payload)
            elif self.path == "/mech/connect/status":
                code, payload = mech_connect_status(data)
                self._send(code, payload)
            elif self.path == "/mech/invoice":
                code, payload = mech_invoice(data)
                self._send(code, payload)
            elif self.path == "/mech/home/add":
                code, payload = mech_home_add(data)
                self._send(code, payload)
            elif self.path == "/mech/home/list":
                code, payload = mech_home_list(data)
                self._send(code, payload)
            elif self.path == "/mech/file":
                code, payload = mech_file(data)
                self._send(code, payload)
            else:
                self._send(404, {"error": "not found"})
        except Exception as e:  # surface honestly, never fake a result
            self._send(500, {"error": str(e)[:400]})


def main(argv):
    if len(argv) >= 2 and argv[1] == "serve":
        port = int(argv[2]) if len(argv) > 2 else 8792
        server = HTTPServer(("127.0.0.1", port), Handler)
        print(f"mechanic middleman on http://127.0.0.1:{port} "
              f"(model {MODEL}, transport {TRANSPORT}, "
              f"brain {'online' if brain_online() else 'offline'})")
        server.serve_forever()
        return 0
    if len(argv) >= 3 and argv[1] == "test-ask":
        print(json.dumps(mech_ask({"text": argv[2]}), indent=2))
        return 0
    if len(argv) >= 2 and argv[1] == "test-loop":
        # Offline round trip: case -> outcome -> recall (§12 proof).
        first = mech_ask({
            "text": "Track keeps slipping off the front roller",
            "machine": {"make": "Barreto", "model": "20RTK",
                        "engine": "Kohler"},
            "symptom": "track keeps slipping off the front roller",
            "manual_source": "Barreto 20RTK Owner's Manual — track tension",
            "fix_attempted": "retract idler, re-seat track, tension to 1/2 in sag",
        })
        outcome = mech_outcome({"case_id": first["case_id"],
                                "outcome": "fixed"})
        second = mech_ask({
            "text": "My Barreto trencher track slipped off again",
            "machine": {"make": "Barreto", "model": "20RTK"},
            "symptom": "track slipped off the roller",
        })
        print(json.dumps({
            "first_case": first["case_id"],
            "first_patterns": len(first["patterns_consulted"]),
            "outcome_pattern_banked": outcome["pattern"] is not None,
            "second_case_patterns_recalled": len(second["patterns_consulted"]),
            "stats": learning_loop.stats(),
        }, indent=2))
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
