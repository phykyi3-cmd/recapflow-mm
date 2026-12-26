"""SQLite License Key, Free Trial, Forever-Free Basic & VIP Supporter (KBZPay/WavePay/AYAPay) System."""
from __future__ import annotations

import os
import secrets
import sqlite3
import string
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

DB_PATH = Path(__file__).resolve().parent.parent / "workspace" / "_recapflow.db"
ADMIN_PASSCODE = os.environ.get("ADMIN_PASSCODE", "recap2026")

PLANS = {
    "1m": {"label": "1 Month VIP", "price_mmk": 5000, "days": 30},
    "6m": {"label": "6 Months VIP (+15 Bonus Days)", "price_mmk": 30000, "days": 195},
    "12m": {"label": "12 Months VIP (+30 Bonus Days)", "price_mmk": 60000, "days": 395},
}


def _conn() -> sqlite3.Connection:
    DB_PATH.parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(str(DB_PATH))
    con.row_factory = sqlite3.Row
    return con


def init_db() -> None:
    with _conn() as con:
        con.executescript(
            """
            CREATE TABLE IF NOT EXISTS licenses (
                code TEXT PRIMARY KEY,
                tier TEXT NOT NULL DEFAULT 'basic',
                expires_at REAL NOT NULL DEFAULT 0,
                max_uses INTEGER NOT NULL DEFAULT 1,
                used_count INTEGER NOT NULL DEFAULT 0,
                note TEXT DEFAULT '',
                created_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS payments (
                id TEXT PRIMARY KEY,
                license_code TEXT NOT NULL,
                plan_id TEXT NOT NULL,
                amount_mmk INTEGER NOT NULL,
                payment_method TEXT NOT NULL,
                payer_name TEXT DEFAULT '',
                screenshot_path TEXT DEFAULT '',
                status TEXT NOT NULL DEFAULT 'pending',
                created_at REAL NOT NULL,
                reviewed_at REAL DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS settings (
                k TEXT PRIMARY KEY,
                v TEXT NOT NULL
            );
            """
        )
        defaults = {
            "license_gate_enabled": os.environ.get("LICENSE_GATE_ENABLED", "false").lower(),
            "kbzpay_info": "KBZPay — 09-XXX-XXX-XXX (RecapFlow Admin)",
            "wavepay_info": "WavePay — 09-XXX-XXX-XXX (RecapFlow Admin)",
            "ayapay_info": "AYAPay — 09-XXX-XXX-XXX (RecapFlow Admin)",
            "announcement": "RecapFlow Studio 3.0 Pro • AssemblyAI + Groq Whisper + Gemini Pool + Combine Clips + AI Thumbnail!",
            "telegram_support": "@recapflow_support",
        }
        for k, v in defaults.items():
            con.execute("INSERT OR IGNORE INTO settings (k, v) VALUES (?, ?)", (k, v))

        # Seed a default starter free trial key if none exist
        cnt = con.execute("SELECT COUNT(*) AS c FROM licenses").fetchone()["c"]
        if cnt == 0:
            now = time.time()
            con.execute(
                "INSERT INTO licenses (code, tier, expires_at, max_uses, used_count, note, created_at) VALUES (?, ?, ?, ?, 0, ?, ?)",
                ("FREE-WELCOME3", "vip", now + 3 * 86400, 100, "Default 3-Day Free VIP Trial", now),
            )


def get_all_settings() -> Dict[str, str]:
    with _conn() as con:
        rows = con.execute("SELECT k, v FROM settings").fetchall()
        return {r["k"]: r["v"] for r in rows}


def update_settings(updates: Dict[str, str]) -> Dict[str, str]:
    with _conn() as con:
        for k, v in updates.items():
            con.execute("INSERT OR REPLACE INTO settings (k, v) VALUES (?, ?)", (str(k), str(v)))
    return get_all_settings()


def _random_code(prefix: str = "FREE") -> str:
    alphabet = string.ascii_uppercase + string.digits
    body = "".join(secrets.choice(alphabet) for _ in range(6))
    return f"{prefix}-{body}"


def generate_license_batch(prefix: str = "FREE", days: int = 3, count: int = 10, max_uses: int = 1, note: str = "") -> List[str]:
    count = max(1, min(100, int(count)))
    days = max(1, min(3650, int(days)))
    now = time.time()
    exp = now + days * 86400
    codes: List[str] = []
    with _conn() as con:
        for _ in range(count):
            code = _random_code(prefix.upper()[:6] or "VIP")
            con.execute(
                "INSERT OR IGNORE INTO licenses (code, tier, expires_at, max_uses, used_count, note, created_at) VALUES (?, 'vip', ?, ?, 0, ?, ?)",
                (code, exp, max_uses, note or f"{days}d {prefix}", now),
            )
            codes.append(code)
    return codes


def check_license_status(code: str) -> Dict[str, Any]:
    settings = get_all_settings()
    gate_on = settings.get("license_gate_enabled", "false") == "true"
    code = (code or "").strip().upper()

    if not code:
        return {
            "valid": not gate_on,
            "tier": "vip" if not gate_on else "basic",
            "days_left": 999 if not gate_on else 0,
            "gate_enabled": gate_on,
            "max_duration_sec": 12600 if not gate_on else 1200,
            "message": "Free Open Access" if not gate_on else "Forever-Free Basic (Max 20 min). Enter License Key for VIP.",
        }

    with _conn() as con:
        row = con.execute("SELECT * FROM licenses WHERE code = ?", (code,)).fetchone()
        if not row:
            return {
                "valid": False,
                "tier": "basic",
                "days_left": 0,
                "gate_enabled": gate_on,
                "max_duration_sec": 1200,
                "message": "License Key မမှန်ပါ — Telegram Channel မှ Key အသစ်ယူပါ။",
            }
        now = time.time()
        days_left = max(0, int((row["expires_at"] - now) // 86400))
        is_vip = row["tier"] == "vip" and row["expires_at"] > now
        return {
            "valid": True,
            "code": row["code"],
            "tier": "vip" if is_vip else "basic",
            "days_left": days_left if is_vip else 0,
            "gate_enabled": gate_on,
            "max_duration_sec": 12600 if is_vip else 1200,  # 3.5 hrs VIP vs 20 min Basic
            "message": f"VIP Active • {days_left} days left" if is_vip else "VIP Expired → Forever-Free Basic (Max 20 min)",
        }


def activate_or_create_user_license(code: str) -> Dict[str, Any]:
    code = (code or "").strip().upper()
    with _conn() as con:
        row = con.execute("SELECT * FROM licenses WHERE code = ?", (code,)).fetchone()
        if not row:
            return {"ok": False, "error": "License Key ရှာမတွေ့ပါ။"}
        if row["used_count"] >= row["max_uses"] and row["max_uses"] > 0 and not code.startswith("FREE-"):
            # Already bound, still valid to return status
            pass
        else:
            con.execute("UPDATE licenses SET used_count = used_count + 1 WHERE code = ?", (code,))
    st = check_license_status(code)
    return {"ok": True, **st}


def submit_payment(
    license_code: str,
    plan_id: str,
    payment_method: str,
    payer_name: str,
    screenshot_path: str,
) -> Dict[str, Any]:
    plan = PLANS.get(plan_id) or PLANS["1m"]
    code = (license_code or "").strip().upper()
    now = time.time()

    with _conn() as con:
        # Auto-create a personal license key if user doesn't have one yet!
        if not code:
            code = _random_code("VIP")
            con.execute(
                "INSERT INTO licenses (code, tier, expires_at, max_uses, used_count, note, created_at) VALUES (?, 'basic', ?, 1, 1, 'Auto-created on payment', ?)",
                (code, now, now),
            )
        else:
            existing = con.execute("SELECT code FROM licenses WHERE code = ?", (code,)).fetchone()
            if not existing:
                con.execute(
                    "INSERT INTO licenses (code, tier, expires_at, max_uses, used_count, note, created_at) VALUES (?, 'basic', ?, 1, 1, 'Created on payment', ?)",
                    (code, now, now),
                )

        pay_id = "PAY-" + secrets.token_hex(4).upper()
        con.execute(
            "INSERT INTO payments (id, license_code, plan_id, amount_mmk, payment_method, payer_name, screenshot_path, status, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, 'pending', ?)",
            (pay_id, code, plan_id, plan["price_mmk"], payment_method, payer_name, screenshot_path, now),
        )

    return {"ok": True, "payment_id": pay_id, "license_code": code, "plan": plan, "status": "pending"}


def list_admin_overview() -> Dict[str, Any]:
    with _conn() as con:
        payments = [dict(r) for r in con.execute("SELECT * FROM payments ORDER BY created_at DESC LIMIT 50").fetchall()]
        licenses = [dict(r) for r in con.execute("SELECT * FROM licenses ORDER BY created_at DESC LIMIT 80").fetchall()]
    return {"settings": get_all_settings(), "payments": payments, "licenses": licenses}


def review_payment(payment_id: str, approve: bool) -> Dict[str, Any]:
    now = time.time()
    with _conn() as con:
        row = con.execute("SELECT * FROM payments WHERE id = ?", (payment_id,)).fetchone()
        if not row:
            return {"ok": False, "error": "Payment not found"}
        new_status = "approved" if approve else "rejected"
        con.execute("UPDATE payments SET status = ?, reviewed_at = ? WHERE id = ?", (new_status, now, payment_id))
        if approve:
            plan = PLANS.get(row["plan_id"]) or PLANS["1m"]
            lic = con.execute("SELECT * FROM licenses WHERE code = ?", (row["license_code"],)).fetchone()
            base_time = max(now, float(lic["expires_at"])) if lic else now
            new_exp = base_time + plan["days"] * 86400
            con.execute(
                "INSERT INTO licenses (code, tier, expires_at, max_uses, used_count, note, created_at) VALUES (?, 'vip', ?, 1, 1, ?, ?) "
                "ON CONFLICT(code) DO UPDATE SET tier='vip', expires_at=?",
                (row["license_code"], new_exp, f"VIP {row['plan_id']}", now, new_exp),
            )
    return {"ok": True, "payment_id": payment_id, "status": new_status}
