#!/usr/bin/env python3
"""Mechanic App (working title) — the learning loop (Brain Code §12).

"Make sure from the start the learning loop is at its max" (Daniel,
2026-11-20). This module is that loop, as code:

  - Every case is written to an append-only structured log (JSONL).
  - Outcomes are recorded against the case; a confirmed fix distills
    into the anonymized pattern bank.
  - The pattern bank is consulted BEFORE the brain answers a new case
    (find_patterns), and a pattern's confidence is its record —
    confirmations raise it, failures lower it.
  - NO personal data ever enters the pattern bank: cases are stripped
    of person-fields on the way in, and patterns describe MACHINES,
    never people (PERSON_FIELDS below is enforced, not aspirational).

Storage (all inside the data dir, default: this folder):
  case_log.jsonl    — append-only, one JSON object per line
  pattern_bank.json — {"patterns": [ ... ]}, rewritten atomically

Stdlib only, same as the house middlemen. Safe to import; safe to run
standalone for a smoke test:  python3 learning_loop.py smoke
"""
from __future__ import annotations

import json
import os
import re
import sys
import threading
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
DATA_DIR = Path(os.environ.get("MECH_DATA_DIR", str(HERE)))
CASE_LOG = DATA_DIR / "case_log.jsonl"
PATTERN_BANK = DATA_DIR / "pattern_bank.json"

_LOCK = threading.Lock()

# Fields that identify a PERSON. They are stripped from every case
# before it is logged and can never reach the pattern bank (§12).
PERSON_FIELDS = {
    "name", "full_name", "first_name", "last_name", "email",
    "email_address", "phone", "phone_number", "address", "street",
    "city", "state", "zip", "zipcode", "user_id", "account_id",
    "customer", "customer_name", "owner", "vin_owner",
}

# Symptom words too common to carry signal.
_STOPWORDS = {
    "the", "a", "an", "it", "its", "is", "was", "are", "my", "i",
    "when", "then", "and", "or", "but", "not", "no", "wont", "won't",
    "doesnt", "doesn't", "cant", "can't", "will", "just", "got",
    "get", "has", "have", "had", "this", "that", "with", "from",
    "out", "off", "on", "in", "to", "of", "very", "really",
}


def _now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S%z")


def _norm_text(text: str) -> str:
    return re.sub(r"\s+", " ", (text or "").strip().lower())


def machine_signature(machine: dict | None) -> str:
    """A stable identity string for a machine, from its identifiers:
    year + make + model + engine/motor. Two cases about the same machine
    produce the same signature even if typed differently."""
    if not machine:
        return ""
    parts = []
    for key in ("year", "make", "model", "engine", "motor", "series"):
        val = _norm_text(str(machine.get(key, "")))
        if val:
            parts.append(val)
    return " | ".join(parts)


def symptom_signature(symptom: str) -> list:
    """The symptom distilled to its signal words, sorted — the shape
    the pattern bank matches on."""
    words = re.findall(r"[a-z0-9']+", _norm_text(symptom))
    return sorted({w for w in words if w not in _STOPWORDS and len(w) > 1})


def _strip_person_fields(obj):
    """Recursively drop person-identifying keys (§12 enforcement)."""
    if isinstance(obj, dict):
        return {k: _strip_person_fields(v) for k, v in obj.items()
                if k.lower() not in PERSON_FIELDS}
    if isinstance(obj, list):
        return [_strip_person_fields(v) for v in obj]
    return obj


def _read_bank() -> dict:
    try:
        return json.loads(PATTERN_BANK.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {"patterns": []}


def _write_bank(bank: dict) -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    tmp = PATTERN_BANK.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(bank, indent=2), encoding="utf-8")
    os.replace(tmp, PATTERN_BANK)  # atomic: a crash never half-writes


def _append_case(row: dict) -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    with CASE_LOG.open("a", encoding="utf-8") as f:
        f.write(json.dumps(row) + "\n")


def _find_case(case_id: str) -> dict | None:
    """Latest state of a case: the open row merged with its outcome
    rows (the log is append-only; state is derived, never edited)."""
    if not CASE_LOG.exists():
        return None
    found = None
    for line in CASE_LOG.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        if row.get("case_id") == case_id:
            if found is None:
                found = dict(row)
            else:
                found.update({k: v for k, v in row.items()
                              if k not in ("event", "ts")})
                found.setdefault("events", []).append(row.get("event"))
    return found


def record_case(case: dict) -> str:
    """Open a case and log it, structured (§12). `case` keys:
    machine {make, model, engine/motor, identifiers}, symptom (the
    customer's words), photo_read, manual_source, crosses_offered,
    fix_attempted, obd {codes, live}. Returns the case_id."""
    case = _strip_person_fields(case or {})
    machine = case.get("machine") or {}
    case_id = "case_" + uuid.uuid4().hex[:12]
    row = {
        "event": "case_opened",
        "ts": _now(),
        "case_id": case_id,
        "machine": machine,
        "machine_signature": machine_signature(machine),
        "symptom": case.get("symptom", ""),
        "symptom_signature": symptom_signature(case.get("symptom", "")),
        "photo_read": case.get("photo_read", ""),
        "manual_source": case.get("manual_source", ""),
        "crosses_offered": case.get("crosses_offered", []),
        "fix_attempted": case.get("fix_attempted", ""),
        "obd": case.get("obd"),
        "has_audio": bool(case.get("has_audio")),  # fix round 2026-11-24: the case log was blind to listens (FF12 trace)
        "outcome": None,
    }
    with _LOCK:
        _append_case(row)
    return case_id


def record_outcome(case_id: str, outcome: str, fix: str = "",
                   notes: str = "", parts: list | None = None) -> dict:
    """Record how a case ended. outcome: "fixed" | "not_fixed" |
    "partial" | "routed" (warranty/service/replace per §7).
    A "fixed" outcome distills/updates the pattern bank; a
    "not_fixed" against a banked fix lowers that pattern's record.
    `parts` is the job's installed-parts log (Daniel, 2026-11-22:
    the customer/mechanic edits the job as it goes, extras found
    mid-install included) — it rides the outcome and banks with
    the pattern, so the next same job recalls what was used."""
    outcome = (outcome or "").strip().lower()
    if outcome not in ("fixed", "not_fixed", "partial", "routed"):
        raise ValueError("outcome must be fixed | not_fixed | partial | routed")
    clean_parts = []
    for p in (parts or [])[:50]:
        if isinstance(p, dict) and str(p.get("name", "")).strip():
            try:
                qty = max(1, min(999, int(p.get("quantity") or 1)))
            except (TypeError, ValueError):
                qty = 1
            price = p.get("unit_price")
            if not isinstance(price, (int, float)) or isinstance(price, bool):
                price = None
            clean_parts.append({
                "name": str(p["name"]).strip(),
                "part_number": str(p.get("part_number", "")).strip(),
                "note": str(p.get("note", "")).strip(),
                "quantity": qty,
                "unit_price": price,
                "source": str(p.get("source", "")).strip(),
            })
    with _LOCK:
        case = _find_case(case_id)
        if case is None:
            raise ValueError(f"unknown case_id: {case_id}")
        _append_case({
            "event": "outcome",
            "ts": _now(),
            "case_id": case_id,
            "outcome": outcome,
            "fix_confirmed": fix,
            "outcome_notes": notes,
            "parts_installed": clean_parts,
        })
        pattern = _distill(case, outcome, fix, clean_parts)
    return {"case_id": case_id, "outcome": outcome, "pattern": pattern}


def _distill(case: dict, outcome: str, fix: str,
             parts: list | None = None) -> dict | None:
    """Turn a finished case into bank knowledge. Only machine facts
    travel — the case was already stripped of person fields, and the
    pattern is built from machine/symptom/fix fields only."""
    sig = case.get("machine_signature", "")
    sym = case.get("symptom_signature", [])
    if not sig or not sym:
        return None
    winning_fix = fix or case.get("fix_attempted", "")
    bank = _read_bank()
    patterns = bank.setdefault("patterns", [])
    match = None
    for p in patterns:
        if (p.get("machine_signature") == sig
                and p.get("symptom_signature") == sym):
            match = p
            break
    if match is None:
        if outcome != "fixed":
            return None  # the bank only births patterns from a proven fix
        match = {
            "pattern_id": "pat_" + uuid.uuid4().hex[:10],
            "machine_signature": sig,
            "machine": case.get("machine", {}),
            "symptom_signature": sym,
            "symptom_example": case.get("symptom", ""),
            "manual_source": case.get("manual_source", ""),
            "crosses": case.get("crosses_offered", []),
            "fix": winning_fix,
            "parts": parts or [],
            "confirmations": 0,
            "failures": 0,
            "first_seen": _now(),
            "last_seen": _now(),
        }
        patterns.append(match)
    if outcome == "fixed":
        match["confirmations"] += 1
        if winning_fix:
            match["fix"] = winning_fix
        if parts:
            match["parts"] = parts
        if case.get("crosses_offered"):
            match["crosses"] = case["crosses_offered"]
        if case.get("manual_source"):
            match["manual_source"] = case["manual_source"]
    elif outcome == "not_fixed":
        match["failures"] += 1
    match["last_seen"] = _now()
    match["confidence"] = _confidence(match)
    _write_bank(bank)
    return match


def _confidence(pattern: dict) -> float:
    """Confidence is the record (§12): confirmed fixes over total
    verdicts, pulled toward neutral while the sample is small."""
    wins = pattern.get("confirmations", 0)
    losses = pattern.get("failures", 0)
    total = wins + losses
    if total == 0:
        return 0.0
    # Wilson-ish shrinkage: one lucky fix is not gospel yet.
    return round((wins + 1) / (total + 2), 3)


def find_patterns(machine: dict | None = None, symptom: str = "",
                  limit: int = 5) -> list:
    """Consult the bank BEFORE answering (§12). Matches on machine
    signature first, then symptom-word overlap; ranked by record."""
    sig = machine_signature(machine)
    sym = set(symptom_signature(symptom))
    scored = []
    for p in _read_bank().get("patterns", []):
        score = 0.0
        if sig and p.get("machine_signature") == sig:
            score += 10.0
        elif sig and machine:
            # same make, different model still earns a look
            make = _norm_text(str(machine.get("make", "")))
            if make and make in p.get("machine_signature", ""):
                score += 2.0
        psym = set(p.get("symptom_signature", []))
        if sym and psym:
            overlap = len(sym & psym) / max(1, len(sym | psym))
            score += overlap * 6.0
        if score > 0:
            score += _confidence(p) * 2.0
            scored.append((score, p))
    scored.sort(key=lambda t: (-t[0], -t[1].get("confirmations", 0)))
    out = []
    for score, p in scored[:limit]:
        row = dict(p)
        row["match_score"] = round(score, 2)
        row["confidence"] = _confidence(p)
        out.append(row)
    return out


def stats() -> dict:
    cases = 0
    outcomes = 0
    if CASE_LOG.exists():
        for line in CASE_LOG.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            try:
                row = json.loads(line)
            except json.JSONDecodeError:
                continue
            if row.get("event") == "case_opened":
                cases += 1
            elif row.get("event") == "outcome":
                outcomes += 1
    patterns = _read_bank().get("patterns", [])
    return {
        "cases_logged": cases,
        "outcomes_recorded": outcomes,
        "patterns_banked": len(patterns),
        "total_confirmations": sum(p.get("confirmations", 0) for p in patterns),
        "total_failures": sum(p.get("failures", 0) for p in patterns),
    }


def _smoke() -> int:
    """Standalone round-trip against a throwaway data dir."""
    import tempfile
    global DATA_DIR, CASE_LOG, PATTERN_BANK
    tmp = Path(tempfile.mkdtemp(prefix="mech-loop-smoke-"))
    DATA_DIR, CASE_LOG, PATTERN_BANK = tmp, tmp / "case_log.jsonl", tmp / "pattern_bank.json"
    cid = record_case({
        "machine": {"make": "Barreto", "model": "20RTK", "engine": "Kohler"},
        "symptom": "track keeps slipping off the front roller",
        "manual_source": "Barreto 20RTK Owner's Manual, track tension",
        "fix_attempted": "retract idler, re-seat track, tension to 1/2 in sag",
        "email": "should-be-stripped@example.com",
    })
    res = record_outcome(cid, "fixed")
    hits = find_patterns({"make": "Barreto", "model": "20RTK"},
                         "track slipping off roller")
    print(json.dumps({"case_id": cid, "pattern": res["pattern"],
                      "recall_hits": len(hits), "stats": stats()}, indent=2))
    ok = (res["pattern"] is not None and len(hits) == 1
          and "email" not in json.dumps(res["pattern"]))
    print("SMOKE", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "smoke":
        sys.exit(_smoke())
    print(__doc__)
    sys.exit(2)
