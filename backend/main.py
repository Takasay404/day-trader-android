"""Private MT5 bridge for Forex MT5 Trader.

Run on the same Windows machine or VPS as the MetaTrader 5 terminal.
LIVE TRADING MODE: Real money at risk. Enable only after full testing.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
import re
import sqlite3
import threading
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any, Literal

import MetaTrader5 as mt5
from dotenv import load_dotenv
from fastapi import Depends, FastAPI, Header, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field, field_validator

load_dotenv()

API_TOKEN = os.getenv("MT5_BRIDGE_API_TOKEN", "")
MT5_MODE = os.getenv("MT5_MODE", "demo").lower()
LIVE_TRADING_ENABLED = os.getenv("LIVE_TRADING_ENABLED", "false").lower() == "true"
ALLOWED_ACCOUNT_LOGIN = os.getenv("ALLOWED_ACCOUNT_LOGIN", "").strip()
MAX_RISK_PER_TRADE = float(os.getenv("MAX_RISK_PER_TRADE", "50"))
MAX_DAILY_RISK = float(os.getenv("MAX_DAILY_RISK", "100"))
MAX_VOLUME = float(os.getenv("MAX_VOLUME", "1"))
MAX_SPREAD_PIPS = float(os.getenv("MAX_SPREAD_PIPS", "3"))
DATABASE_PATH = os.getenv("DATABASE_PATH", "mt5_bridge.sqlite3")
AUDIT_LOG_PATH = os.getenv("AUDIT_LOG_PATH", "audit.log")
KILL_SWITCH = os.getenv("KILL_SWITCH", "0").strip() == "1"
MT5_PATH = os.getenv("MT5_PATH", "").strip() or None
MT5_LOGIN = os.getenv("MT5_LOGIN", "").strip()
MT5_PASSWORD = os.getenv("MT5_PASSWORD", "")
MT5_SERVER = os.getenv("MT5_SERVER", "").strip()

SYMBOL_RE = re.compile(r"^[A-Za-z0-9._-]{1,32}$")
DB_LOCK = threading.Lock()
MT5_LOCK = threading.RLock()

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
    handlers=[
        logging.FileHandler(AUDIT_LOG_PATH),
        logging.StreamHandler(),
    ],
)
audit_log = logging.getLogger("audit")

app = FastAPI(title="Forex MT5 Bridge", version="0.2.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=[],
    allow_credentials=False,
    allow_methods=["GET", "POST"],
    allow_headers=["Authorization", "Content-Type"],
)


class OrderIntent(BaseModel):
    symbol: str = Field(min_length=1, max_length=32)
    side: Literal["buy", "sell"]
    volume: float = Field(gt=0, le=1000)
    sl: float = Field(gt=0)
    tp: float = Field(gt=0)
    deviation: int = Field(default=20, ge=0, le=1000)
    idempotency_key: str = Field(min_length=16, max_length=128)

    @field_validator("symbol")
    @classmethod
    def symbol_is_safe(cls, value: str) -> str:
        value = value.strip().upper()
        if not SYMBOL_RE.fullmatch(value):
            raise ValueError("invalid broker symbol")
        return value


class ConfirmedOrder(BaseModel):
    intent_hash: str = Field(min_length=64, max_length=64)
    idempotency_key: str = Field(min_length=16, max_length=128)
    symbol: str = Field(min_length=1, max_length=32)
    side: Literal["buy", "sell"]
    volume: float = Field(gt=0, le=1000)
    entry: float = Field(gt=0)
    sl: float = Field(gt=0)
    tp: float = Field(gt=0)
    estimated_loss: float = Field(ge=0)
    estimated_margin: float = Field(ge=0)
    expires_at: str
    mode: str

    @field_validator("symbol")
    @classmethod
    def confirmed_symbol_is_safe(cls, value: str) -> str:
        value = value.strip().upper()
        if not SYMBOL_RE.fullmatch(value):
            raise ValueError("invalid broker symbol")
        return value


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def iso_now() -> str:
    return utc_now().isoformat()


def token_fingerprint(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def canonical_json(value: dict[str, Any]) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def json_hash(value: dict[str, Any]) -> str:
    return hashlib.sha256(canonical_json(value).encode("utf-8")).hexdigest()


def db() -> sqlite3.Connection:
    connection = sqlite3.connect(DATABASE_PATH, timeout=10)
    connection.row_factory = sqlite3.Row
    connection.execute(
        """CREATE TABLE IF NOT EXISTS order_intents (
            idempotency_key TEXT PRIMARY KEY,
            token_hash TEXT NOT NULL,
            intent_hash TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            status TEXT NOT NULL,
            result_json TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        )"""
    )
    connection.execute(
        """CREATE TABLE IF NOT EXISTS daily_risk (
            account_login INTEGER NOT NULL,
            date TEXT NOT NULL,
            total_loss REAL NOT NULL,
            order_count INTEGER NOT NULL,
            PRIMARY KEY (account_login, date)
        )"""
    )
    connection.commit()
    return connection


def auth(authorization: str = Header(default="")) -> str:
    if not API_TOKEN:
        raise HTTPException(status_code=503, detail="bridge token is not configured")
    scheme, _, supplied = authorization.partition(" ")
    if scheme.lower() != "bearer" or not supplied or not hmac.compare_digest(supplied, API_TOKEN):
        raise HTTPException(status_code=401, detail="invalid bridge token")
    return supplied


def mt5_ready() -> None:
    with MT5_LOCK:
        if mt5.terminal_info() is not None:
            return
        kwargs: dict[str, Any] = {}
        if MT5_PATH:
            kwargs["path"] = MT5_PATH
        if MT5_LOGIN:
            kwargs["login"] = int(MT5_LOGIN)
        if MT5_PASSWORD:
            kwargs["password"] = MT5_PASSWORD
        if MT5_SERVER:
            kwargs["server"] = MT5_SERVER
        if not mt5.initialize(**kwargs):
            raise HTTPException(status_code=503, detail=f"MT5 unavailable: {mt5.last_error()}")


def account_info() -> Any:
    mt5_ready()
    info = mt5.account_info()
    if info is None:
        raise HTTPException(status_code=503, detail=f"MT5 account unavailable: {mt5.last_error()}")
    if ALLOWED_ACCOUNT_LOGIN and str(info.login) != ALLOWED_ACCOUNT_LOGIN:
        raise HTTPException(status_code=403, detail="connected MT5 account is not allowlisted")
    return info


def symbol_info(symbol: str) -> Any:
    if not SYMBOL_RE.fullmatch(symbol):
        raise HTTPException(status_code=400, detail="invalid symbol")
    mt5_ready()
    info = mt5.symbol_info(symbol)
    if info is None:
        raise HTTPException(status_code=404, detail=f"symbol not found at broker: {symbol}")
    if not info.visible and not mt5.symbol_select(symbol, True):
        raise HTTPException(status_code=409, detail=f"symbol is not visible: {symbol}")
    return info


def tick_for(symbol: str) -> Any:
    tick = mt5.symbol_info_tick(symbol)
    if tick is None or not tick.bid or not tick.ask:
        raise HTTPException(status_code=503, detail=f"no usable tick for {symbol}")
    return tick


def pip_size(info: Any) -> float:
    point = float(info.point)
    return point * 10 if int(info.digits) in (3, 5) else point


def volume_is_valid(volume: float, info: Any) -> bool:
    minimum = float(info.volume_min)
    maximum = min(float(info.volume_max), MAX_VOLUME)
    step = float(info.volume_step)
    if volume < minimum - 1e-10 or volume > maximum + 1e-10:
        return False
    steps = round((volume - minimum) / step)
    return abs(minimum + steps * step - volume) < max(step / 1000, 1e-9)


def order_type(side: str) -> int:
    return mt5.ORDER_TYPE_BUY if side == "buy" else mt5.ORDER_TYPE_SELL


def risk_payload(intent: OrderIntent, info: Any, tick: Any, account: Any) -> dict[str, Any]:
    entry = float(tick.ask if intent.side == "buy" else tick.bid)
    pip = pip_size(info)
    spread_pips = (float(tick.ask) - float(tick.bid)) / pip
    if spread_pips > MAX_SPREAD_PIPS:
        raise HTTPException(status_code=409, detail=f"spread {spread_pips:.2f} pips exceeds limit")
    if not volume_is_valid(intent.volume, info):
        raise HTTPException(status_code=422, detail=f"volume must be between {info.volume_min} and {min(info.volume_max, MAX_VOLUME)} in steps of {info.volume_step}")
    if intent.side == "buy" and not (intent.sl < entry < intent.tp):
        raise HTTPException(status_code=422, detail="BUY requires SL < current ask < TP")
    if intent.side == "sell" and not (intent.tp < entry < intent.sl):
        raise HTTPException(status_code=422, detail="SELL requires TP < current bid < SL")

    minimum_distance = float(info.trade_stops_level) * float(info.point)
    if minimum_distance and (abs(entry - intent.sl) < minimum_distance or abs(intent.tp - entry) < minimum_distance):
        raise HTTPException(status_code=422, detail=f"SL/TP must be at least {minimum_distance} away for this broker symbol")

    loss = mt5.order_calc_profit(order_type(intent.side), intent.symbol, intent.volume, entry, intent.sl)
    margin = mt5.order_calc_margin(order_type(intent.side), intent.symbol, intent.volume, entry)
    if loss is None:
        raise HTTPException(status_code=422, detail=f"broker could not calculate loss: {mt5.last_error()}")
    estimated_loss = abs(float(loss))
    if estimated_loss > MAX_RISK_PER_TRADE:
        raise HTTPException(status_code=422, detail=f"estimated loss {estimated_loss:.2f} exceeds server limit {MAX_RISK_PER_TRADE:.2f}")
    estimated_margin = abs(float(margin or 0))
    if estimated_margin > float(account.margin_free):
        raise HTTPException(status_code=422, detail="free margin is insufficient")

    request = {
        "action": mt5.TRADE_ACTION_DEAL,
        "symbol": intent.symbol,
        "volume": intent.volume,
        "type": order_type(intent.side),
        "price": entry,
        "sl": intent.sl,
        "tp": intent.tp,
        "deviation": intent.deviation,
        "magic": 260128,
        "comment": f"forex-app:{intent.idempotency_key[:24]}",
        "type_time": mt5.ORDER_TIME_GTC,
        "type_filling": getattr(info, "filling_mode", mt5.ORDER_FILLING_IOC),
    }
    check = mt5.order_check(request)
    if check is None:
        raise HTTPException(status_code=422, detail=f"broker order check unavailable: {mt5.last_error()}")
    check_retcode = int(getattr(check, "retcode", -1))
    if check_retcode not in (0, mt5.TRADE_RETCODE_DONE):
        raise HTTPException(status_code=422, detail=f"broker rejected order check: {check_retcode} {getattr(check, 'comment', '')}")

    return {
        "symbol": intent.symbol,
        "side": intent.side,
        "volume": intent.volume,
        "entry": entry,
        "sl": intent.sl,
        "tp": intent.tp,
        "deviation": intent.deviation,
        "estimated_loss": estimated_loss,
        "estimated_margin": estimated_margin,
        "spread_pips": spread_pips,
        "account_login": int(account.login),
        "quote_time_msc": int(getattr(tick, "time_msc", 0)),
        "broker_request": request,
    }


@app.get("/health")
def health() -> dict[str, Any]:
    connected = False
    try:
        connected = mt5.terminal_info() is not None
    except Exception:
        connected = False
    return {
        "ok": True,
        "mt5_connected": connected,
        "mode": MT5_MODE,
        "live_enabled": LIVE_TRADING_ENABLED,
        "kill_switch": KILL_SWITCH,
    }


@app.get("/api/v1/quotes")
def quotes(symbols: str = Query(min_length=1, max_length=512), _: str = Depends(auth)) -> dict[str, Any]:
    account_info()
    requested = [item.strip().upper() for item in symbols.split(",") if item.strip()]
    if not requested or len(requested) > 30:
        raise HTTPException(status_code=400, detail="provide 1-30 symbols")
    result = []
    for symbol in requested:
        info = symbol_info(symbol)
        tick = tick_for(symbol)
        result.append({
            "symbol": symbol,
            "bid": float(tick.bid),
            "ask": float(tick.ask),
            "spread_pips": (float(tick.ask) - float(tick.bid)) / pip_size(info),
            "time": datetime.fromtimestamp(float(tick.time), timezone.utc).isoformat(),
            "time_msc": int(getattr(tick, "time_msc", 0)),
        })
    return {"quotes": result, "server_time": iso_now(), "mode": MT5_MODE}


@app.get("/api/v1/account")
def account(_: str = Depends(auth)) -> dict[str, Any]:
    info = account_info()
    return {
        "login": int(info.login),
        "server": str(info.server),
        "currency": str(info.currency),
        "balance": float(info.balance),
        "equity": float(info.equity),
        "margin_free": float(info.margin_free),
        "mode": MT5_MODE,
        "server_time": iso_now(),
    }


@app.get("/api/v1/positions")
def positions(_: str = Depends(auth)) -> dict[str, Any]:
    account_info()
    raw = mt5.positions_get()
    if raw is None:
        return {"positions": []}
    output = []
    for position in raw:
        output.append({
            "ticket": int(position.ticket),
            "symbol": str(position.symbol),
            "side": "buy" if int(position.type) == mt5.POSITION_TYPE_BUY else "sell",
            "volume": float(position.volume),
            "price_open": float(position.price_open),
            "sl": float(position.sl),
            "tp": float(position.tp),
            "profit": float(position.profit),
        })
    return {"positions": output}


@app.post("/api/v1/orders/preview")
def order_preview(intent: OrderIntent, token: str = Depends(auth)) -> dict[str, Any]:
    account = account_info()
    info = symbol_info(intent.symbol)
    tick = tick_for(intent.symbol)
    risk = risk_payload(intent, info, tick, account)
    payload = {key: value for key, value in risk.items() if key != "broker_request"}
    payload["intent_id"] = intent.idempotency_key
    intent_hash = json_hash(payload)
    expires = utc_now() + timedelta(seconds=30)
    stored = {
        "intent_hash": intent_hash,
        "idempotency_key": intent.idempotency_key,
        "symbol": intent.symbol,
        "side": intent.side,
        "volume": intent.volume,
        "entry": risk["entry"],
        "sl": intent.sl,
        "tp": intent.tp,
        "estimated_loss": risk["estimated_loss"],
        "estimated_margin": risk["estimated_margin"],
        "deviation": intent.deviation,
        "expires_at": expires.isoformat(),
        "mode": MT5_MODE,
        "account_login": int(account.login),
        "broker_request": risk["broker_request"],
    }
    with DB_LOCK, db() as connection:
        existing = connection.execute("SELECT * FROM order_intents WHERE idempotency_key = ?", (intent.idempotency_key,)).fetchone()
        if existing and existing["intent_hash"] != intent_hash:
            raise HTTPException(status_code=409, detail="idempotency key already belongs to another order")
        if not existing:
            now = iso_now()
            connection.execute("INSERT INTO order_intents VALUES (?, ?, ?, ?, ?, ?, ?, ?)", (intent.idempotency_key, token_fingerprint(token), intent_hash, canonical_json(stored), "previewed", None, now, now))
            connection.commit()
    audit_log.info(f"PREVIEW {intent.side.upper()} {intent.volume} {intent.symbol} SL={intent.sl} TP={intent.tp} Loss={risk['estimated_loss']:.2f} Account={account.login}")
    return {key: stored[key] for key in ("intent_hash", "idempotency_key", "symbol", "side", "volume", "entry", "sl", "tp", "estimated_loss", "estimated_margin", "expires_at", "mode")}


@app.post("/api/v1/orders/confirm")
def order_confirm(confirmed: ConfirmedOrder, token: str = Depends(auth)) -> dict[str, Any]:
    if KILL_SWITCH:
        audit_log.warning(f"KILL_SWITCH active - blocked confirm {confirmed.symbol} {confirmed.side} {confirmed.volume}")
        raise HTTPException(status_code=503, detail="trading disabled: kill switch active")
    account = account_info()
    if confirmed.mode != MT5_MODE:
        raise HTTPException(status_code=409, detail="order mode does not match server mode")
    if MT5_MODE == "live":
        if not LIVE_TRADING_ENABLED:
            audit_log.warning(f"LIVE_TRADING_ENABLED=false - blocked live order {confirmed.symbol} {confirmed.side}")
            raise HTTPException(status_code=403, detail="live trading is disabled on server")
        if not ALLOWED_ACCOUNT_LOGIN:
            audit_log.warning("ALLOWED_ACCOUNT_LOGIN not set - live orders blocked")
            raise HTTPException(status_code=403, detail="live trading allowlist is not configured")
    try:
        expiry = datetime.fromisoformat(confirmed.expires_at)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail="invalid preview expiry") from exc
    if expiry <= utc_now():
        raise HTTPException(status_code=409, detail="preview expired; create a new preview")

    with DB_LOCK, db() as connection:
        today = utc_now().date().isoformat()
        daily_row = connection.execute("SELECT * FROM daily_risk WHERE account_login = ? AND date = ?", (int(account.login), today)).fetchone()
        daily_loss = daily_row["total_loss"] if daily_row else 0
        if daily_loss + confirmed.estimated_loss > MAX_DAILY_RISK:
            audit_log.warning(f"DAILY_RISK limit ({MAX_DAILY_RISK}) exceeded for account {account.login}: current={daily_loss:.2f} + new={confirmed.estimated_loss:.2f}")
            raise HTTPException(status_code=429, detail=f"daily risk limit exceeded: {daily_loss:.2f} + {confirmed.estimated_loss:.2f} > {MAX_DAILY_RISK:.2f}")

        row = connection.execute("SELECT * FROM order_intents WHERE idempotency_key = ?", (confirmed.idempotency_key,)).fetchone()
        if row is None:
            raise HTTPException(status_code=404, detail="preview not found")
        if not hmac.compare_digest(row["token_hash"], token_fingerprint(token)):
            raise HTTPException(status_code=403, detail="preview belongs to another session")
        if row["intent_hash"] != confirmed.intent_hash:
            raise HTTPException(status_code=409, detail="preview hash mismatch")
        if row["status"] in ("submitted", "filled", "partial_fill", "placed", "rejected") and row["result_json"]:
            return json.loads(row["result_json"])
        stored = json.loads(row["payload_json"])
        if stored["account_login"] != int(account.login):
            raise HTTPException(status_code=409, detail="MT5 account changed since preview")
        connection.execute("UPDATE order_intents SET status = ?, updated_at = ? WHERE idempotency_key = ?", ("submitting", iso_now(), confirmed.idempotency_key))
        connection.commit()

    # Re-fetch the tick and check the same intent before sending.
    info = symbol_info(confirmed.symbol)
    tick = tick_for(confirmed.symbol)
    current_entry = float(tick.ask if confirmed.side == "buy" else tick.bid)
    if abs(current_entry - confirmed.entry) > float(info.point) * max(1, confirmed.estimated_margin * 0 + 20):
        raise HTTPException(status_code=409, detail="quote moved; create a new preview")
    request = stored["broker_request"]
    request["price"] = current_entry
    request["comment"] = f"forex-app:{confirmed.idempotency_key[:24]}"

    audit_log.info(f"EXECUTE {confirmed.side.upper()} {confirmed.volume} {confirmed.symbol} Entry={current_entry} SL={confirmed.sl} TP={confirmed.tp} Account={account.login} Idempotency={confirmed.idempotency_key[:16]}")

    result = mt5.order_send(request)
    if result is None:
        result_json = {"status": "unknown", "detail": str(mt5.last_error()), "idempotency_key": confirmed.idempotency_key}
        status = "unknown_reconcile"
    else:
        retcode = int(result.retcode)
        filled = retcode in (mt5.TRADE_RETCODE_DONE, mt5.TRADE_RETCODE_DONE_PARTIAL)
        placed = retcode == mt5.TRADE_RETCODE_PLACED
        status = "filled" if retcode == mt5.TRADE_RETCODE_DONE else "partial_fill" if retcode == mt5.TRADE_RETCODE_DONE_PARTIAL else "placed" if placed else "rejected"
        result_json = {"status": status, "retcode": retcode, "comment": str(result.comment), "order": int(result.order), "deal": int(result.deal), "idempotency_key": confirmed.idempotency_key}
        audit_log.info(f"RESULT {status} Retcode={retcode} Order={result.order} Deal={result.deal} Comment={result.comment}")

    with DB_LOCK, db() as connection:
        connection.execute("UPDATE order_intents SET status = ?, result_json = ?, updated_at = ? WHERE idempotency_key = ?", (status, canonical_json(result_json), iso_now(), confirmed.idempotency_key))
        if status in ("filled", "partial_fill"):
            if daily_row:
                connection.execute("UPDATE daily_risk SET total_loss = ?, order_count = ? WHERE account_login = ? AND date = ?", (daily_loss + confirmed.estimated_loss, daily_row["order_count"] + 1, int(account.login), today))
            else:
                connection.execute("INSERT INTO daily_risk VALUES (?, ?, ?, ?)", (int(account.login), today, confirmed.estimated_loss, 1))
        connection.commit()
    return result_json

app.add_middleware(
    CORSMiddleware,
    allow_origins=[],
    allow_credentials=False,
    allow_methods=["GET", "POST"],
    allow_headers=["Authorization", "Content-Type"],
)


class OrderIntent(BaseModel):
    symbol: str = Field(min_length=1, max_length=32)
    side: Literal["buy", "sell"]
    volume: float = Field(gt=0, le=1000)
    sl: float = Field(gt=0)
    tp: float = Field(gt=0)
    deviation: int = Field(default=20, ge=0, le=1000)
    idempotency_key: str = Field(min_length=16, max_length=128)

    @field_validator("symbol")
    @classmethod
    def symbol_is_safe(cls, value: str) -> str:
        value = value.strip().upper()
        if not SYMBOL_RE.fullmatch(value):
            raise ValueError("invalid broker symbol")
        return value


class ConfirmedOrder(BaseModel):
    intent_hash: str = Field(min_length=64, max_length=64)
    idempotency_key: str = Field(min_length=16, max_length=128)
    symbol: str = Field(min_length=1, max_length=32)
    side: Literal["buy", "sell"]
    volume: float = Field(gt=0, le=1000)
    entry: float = Field(gt=0)
    sl: float = Field(gt=0)
    tp: float = Field(gt=0)
    estimated_loss: float = Field(ge=0)
    estimated_margin: float = Field(ge=0)
    expires_at: str
    mode: str

    @field_validator("symbol")
    @classmethod
    def confirmed_symbol_is_safe(cls, value: str) -> str:
        value = value.strip().upper()
        if not SYMBOL_RE.fullmatch(value):
            raise ValueError("invalid broker symbol")
        return value


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def iso_now() -> str:
    return utc_now().isoformat()


def token_fingerprint(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def canonical_json(value: dict[str, Any]) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def json_hash(value: dict[str, Any]) -> str:
    return hashlib.sha256(canonical_json(value).encode("utf-8")).hexdigest()


def db() -> sqlite3.Connection:
    connection = sqlite3.connect(DATABASE_PATH, timeout=10)
    connection.row_factory = sqlite3.Row
    connection.execute(
        """CREATE TABLE IF NOT EXISTS order_intents (
            idempotency_key TEXT PRIMARY KEY,
            token_hash TEXT NOT NULL,
            intent_hash TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            status TEXT NOT NULL,
            result_json TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        )"""
    )
    connection.commit()
    return connection


def auth(authorization: str = Header(default="")) -> str:
    if not API_TOKEN:
        raise HTTPException(status_code=503, detail="bridge token is not configured")
    scheme, _, supplied = authorization.partition(" ")
    if scheme.lower() != "bearer" or not supplied or not hmac.compare_digest(supplied, API_TOKEN):
        raise HTTPException(status_code=401, detail="invalid bridge token")
    return supplied


def mt5_ready() -> None:
    with MT5_LOCK:
        if mt5.terminal_info() is not None:
            return
        kwargs: dict[str, Any] = {}
        if MT5_PATH:
            kwargs["path"] = MT5_PATH
        if MT5_LOGIN:
            kwargs["login"] = int(MT5_LOGIN)
        if MT5_PASSWORD:
            kwargs["password"] = MT5_PASSWORD
        if MT5_SERVER:
            kwargs["server"] = MT5_SERVER
        if not mt5.initialize(**kwargs):
            raise HTTPException(status_code=503, detail=f"MT5 unavailable: {mt5.last_error()}")


def account_info() -> Any:
    mt5_ready()
    info = mt5.account_info()
    if info is None:
        raise HTTPException(status_code=503, detail=f"MT5 account unavailable: {mt5.last_error()}")
    if ALLOWED_ACCOUNT_LOGIN and str(info.login) != ALLOWED_ACCOUNT_LOGIN:
        raise HTTPException(status_code=403, detail="connected MT5 account is not allowlisted")
    return info


def symbol_info(symbol: str) -> Any:
    if not SYMBOL_RE.fullmatch(symbol):
        raise HTTPException(status_code=400, detail="invalid symbol")
    mt5_ready()
    info = mt5.symbol_info(symbol)
    if info is None:
        raise HTTPException(status_code=404, detail=f"symbol not found at broker: {symbol}")
    if not info.visible and not mt5.symbol_select(symbol, True):
        raise HTTPException(status_code=409, detail=f"symbol is not visible: {symbol}")
    return info


def tick_for(symbol: str) -> Any:
    tick = mt5.symbol_info_tick(symbol)
    if tick is None or not tick.bid or not tick.ask:
        raise HTTPException(status_code=503, detail=f"no usable tick for {symbol}")
    return tick


def pip_size(info: Any) -> float:
    point = float(info.point)
    return point * 10 if int(info.digits) in (3, 5) else point


def volume_is_valid(volume: float, info: Any) -> bool:
    minimum = float(info.volume_min)
    maximum = min(float(info.volume_max), MAX_VOLUME)
    step = float(info.volume_step)
    if volume < minimum - 1e-10 or volume > maximum + 1e-10:
        return False
    steps = round((volume - minimum) / step)
    return abs(minimum + steps * step - volume) < max(step / 1000, 1e-9)


def order_type(side: str) -> int:
    return mt5.ORDER_TYPE_BUY if side == "buy" else mt5.ORDER_TYPE_SELL


def risk_payload(intent: OrderIntent, info: Any, tick: Any, account: Any) -> dict[str, Any]:
    entry = float(tick.ask if intent.side == "buy" else tick.bid)
    pip = pip_size(info)
    spread_pips = (float(tick.ask) - float(tick.bid)) / pip
    if spread_pips > MAX_SPREAD_PIPS:
        raise HTTPException(status_code=409, detail=f"spread {spread_pips:.2f} pips exceeds limit")
    if not volume_is_valid(intent.volume, info):
        raise HTTPException(status_code=422, detail=f"volume must be between {info.volume_min} and {min(info.volume_max, MAX_VOLUME)} in steps of {info.volume_step}")
    if intent.side == "buy" and not (intent.sl < entry < intent.tp):
        raise HTTPException(status_code=422, detail="BUY requires SL < current ask < TP")
    if intent.side == "sell" and not (intent.tp < entry < intent.sl):
        raise HTTPException(status_code=422, detail="SELL requires TP < current bid < SL")

    minimum_distance = float(info.trade_stops_level) * float(info.point)
    if minimum_distance and (abs(entry - intent.sl) < minimum_distance or abs(intent.tp - entry) < minimum_distance):
        raise HTTPException(status_code=422, detail=f"SL/TP must be at least {minimum_distance} away for this broker symbol")

    loss = mt5.order_calc_profit(order_type(intent.side), intent.symbol, intent.volume, entry, intent.sl)
    margin = mt5.order_calc_margin(order_type(intent.side), intent.symbol, intent.volume, entry)
    if loss is None:
        raise HTTPException(status_code=422, detail=f"broker could not calculate loss: {mt5.last_error()}")
    estimated_loss = abs(float(loss))
    if estimated_loss > MAX_RISK_PER_TRADE:
        raise HTTPException(status_code=422, detail=f"estimated loss {estimated_loss:.2f} exceeds server limit {MAX_RISK_PER_TRADE:.2f}")
    estimated_margin = abs(float(margin or 0))
    if estimated_margin > float(account.margin_free):
        raise HTTPException(status_code=422, detail="free margin is insufficient")

    request = {
        "action": mt5.TRADE_ACTION_DEAL,
        "symbol": intent.symbol,
        "volume": intent.volume,
        "type": order_type(intent.side),
        "price": entry,
        "sl": intent.sl,
        "tp": intent.tp,
        "deviation": intent.deviation,
        "magic": 260128,
        "comment": f"forex-app:{intent.idempotency_key[:24]}",
        "type_time": mt5.ORDER_TIME_GTC,
        "type_filling": getattr(info, "filling_mode", mt5.ORDER_FILLING_IOC),
    }
    check = mt5.order_check(request)
    if check is None:
        raise HTTPException(status_code=422, detail=f"broker order check unavailable: {mt5.last_error()}")
    check_retcode = int(getattr(check, "retcode", -1))
    if check_retcode not in (0, mt5.TRADE_RETCODE_DONE):
        raise HTTPException(status_code=422, detail=f"broker rejected order check: {check_retcode} {getattr(check, 'comment', '')}")

    return {
        "symbol": intent.symbol,
        "side": intent.side,
        "volume": intent.volume,
        "entry": entry,
        "sl": intent.sl,
        "tp": intent.tp,
        "deviation": intent.deviation,
        "estimated_loss": estimated_loss,
        "estimated_margin": estimated_margin,
        "spread_pips": spread_pips,
        "account_login": int(account.login),
        "quote_time_msc": int(getattr(tick, "time_msc", 0)),
        "broker_request": request,
    }


@app.get("/health")
def health() -> dict[str, Any]:
    connected = False
    try:
        connected = mt5.terminal_info() is not None
    except Exception:
        connected = False
    return {"ok": True, "mt5_connected": connected, "mode": MT5_MODE, "live_enabled": LIVE_TRADING_ENABLED}


@app.get("/api/v1/quotes")
def quotes(symbols: str = Query(min_length=1, max_length=512), _: str = Depends(auth)) -> dict[str, Any]:
    account_info()
    requested = [item.strip().upper() for item in symbols.split(",") if item.strip()]
    if not requested or len(requested) > 30:
        raise HTTPException(status_code=400, detail="provide 1-30 symbols")
    result = []
    for symbol in requested:
        info = symbol_info(symbol)
        tick = tick_for(symbol)
        result.append({
            "symbol": symbol,
            "bid": float(tick.bid),
            "ask": float(tick.ask),
            "spread_pips": (float(tick.ask) - float(tick.bid)) / pip_size(info),
            "time": datetime.fromtimestamp(float(tick.time), timezone.utc).isoformat(),
            "time_msc": int(getattr(tick, "time_msc", 0)),
        })
    return {"quotes": result, "server_time": iso_now(), "mode": MT5_MODE}


@app.get("/api/v1/account")
def account(_: str = Depends(auth)) -> dict[str, Any]:
    info = account_info()
    return {
        "login": int(info.login),
        "server": str(info.server),
        "currency": str(info.currency),
        "balance": float(info.balance),
        "equity": float(info.equity),
        "margin_free": float(info.margin_free),
        "mode": MT5_MODE,
        "server_time": iso_now(),
    }


@app.get("/api/v1/positions")
def positions(_: str = Depends(auth)) -> dict[str, Any]:
    account_info()
    raw = mt5.positions_get()
    if raw is None:
        return {"positions": []}
    output = []
    for position in raw:
        output.append({
            "ticket": int(position.ticket),
            "symbol": str(position.symbol),
            "side": "buy" if int(position.type) == mt5.POSITION_TYPE_BUY else "sell",
            "volume": float(position.volume),
            "price_open": float(position.price_open),
            "sl": float(position.sl),
            "tp": float(position.tp),
            "profit": float(position.profit),
        })
    return {"positions": output}


@app.post("/api/v1/orders/preview")
def order_preview(intent: OrderIntent, token: str = Depends(auth)) -> dict[str, Any]:
    account = account_info()
    info = symbol_info(intent.symbol)
    tick = tick_for(intent.symbol)
    risk = risk_payload(intent, info, tick, account)
    payload = {key: value for key, value in risk.items() if key != "broker_request"}
    payload["intent_id"] = intent.idempotency_key
    intent_hash = json_hash(payload)
    expires = utc_now() + timedelta(seconds=30)
    stored = {
        "intent_hash": intent_hash,
        "idempotency_key": intent.idempotency_key,
        "symbol": intent.symbol,
        "side": intent.side,
        "volume": intent.volume,
        "entry": risk["entry"],
        "sl": intent.sl,
        "tp": intent.tp,
        "estimated_loss": risk["estimated_loss"],
        "estimated_margin": risk["estimated_margin"],
        "deviation": intent.deviation,
        "expires_at": expires.isoformat(),
        "mode": MT5_MODE,
        "account_login": int(account.login),
        "broker_request": risk["broker_request"],
    }
    with DB_LOCK, db() as connection:
        existing = connection.execute("SELECT * FROM order_intents WHERE idempotency_key = ?", (intent.idempotency_key,)).fetchone()
        if existing and existing["intent_hash"] != intent_hash:
            raise HTTPException(status_code=409, detail="idempotency key already belongs to another order")
        if not existing:
            now = iso_now()
            connection.execute("INSERT INTO order_intents VALUES (?, ?, ?, ?, ?, ?, ?, ?)", (intent.idempotency_key, token_fingerprint(token), intent_hash, canonical_json(stored), "previewed", None, now, now))
            connection.commit()
    return {key: stored[key] for key in ("intent_hash", "idempotency_key", "symbol", "side", "volume", "entry", "sl", "tp", "estimated_loss", "estimated_margin", "expires_at", "mode")}


@app.post("/api/v1/orders/confirm")
def order_confirm(confirmed: ConfirmedOrder, token: str = Depends(auth)) -> dict[str, Any]:
    account = account_info()
    if confirmed.mode != MT5_MODE:
        raise HTTPException(status_code=409, detail="order mode does not match server mode")
    if MT5_MODE == "live" and not LIVE_TRADING_ENABLED:
        raise HTTPException(status_code=403, detail="live trading is disabled on server")
    if MT5_MODE not in ("demo", "live"):
        raise HTTPException(status_code=503, detail="invalid server trading mode")
    try:
        expiry = datetime.fromisoformat(confirmed.expires_at)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail="invalid preview expiry") from exc
    if expiry <= utc_now():
        raise HTTPException(status_code=409, detail="preview expired; create a new preview")

    with DB_LOCK, db() as connection:
        row = connection.execute("SELECT * FROM order_intents WHERE idempotency_key = ?", (confirmed.idempotency_key,)).fetchone()
        if row is None:
            raise HTTPException(status_code=404, detail="preview not found")
        if not hmac.compare_digest(row["token_hash"], token_fingerprint(token)):
            raise HTTPException(status_code=403, detail="preview belongs to another session")
        if row["intent_hash"] != confirmed.intent_hash:
            raise HTTPException(status_code=409, detail="preview hash mismatch")
        if row["status"] in ("submitted", "filled", "partial_fill", "placed", "rejected") and row["result_json"]:
            return json.loads(row["result_json"])
        stored = json.loads(row["payload_json"])
        if stored["account_login"] != int(account.login):
            raise HTTPException(status_code=409, detail="MT5 account changed since preview")
        connection.execute("UPDATE order_intents SET status = ?, updated_at = ? WHERE idempotency_key = ?", ("submitting", iso_now(), confirmed.idempotency_key))
        connection.commit()

    # Re-fetch the tick and check the same intent before sending. Never blindly retry.
    info = symbol_info(confirmed.symbol)
    tick = tick_for(confirmed.symbol)
    current_entry = float(tick.ask if confirmed.side == "buy" else tick.bid)
    if abs(current_entry - confirmed.entry) > float(info.point) * max(1, confirmed.estimated_margin * 0 + 20):
        raise HTTPException(status_code=409, detail="quote moved; create a new preview")
    request = stored["broker_request"]
    request["price"] = current_entry
    request["comment"] = f"forex-app:{confirmed.idempotency_key[:24]}"
    result = mt5.order_send(request)
    if result is None:
        result_json = {"status": "unknown", "detail": str(mt5.last_error()), "idempotency_key": confirmed.idempotency_key}
        status = "unknown_reconcile"
    else:
        retcode = int(result.retcode)
        filled = retcode in (mt5.TRADE_RETCODE_DONE, mt5.TRADE_RETCODE_DONE_PARTIAL)
        placed = retcode == mt5.TRADE_RETCODE_PLACED
        status = "filled" if retcode == mt5.TRADE_RETCODE_DONE else "partial_fill" if retcode == mt5.TRADE_RETCODE_DONE_PARTIAL else "placed" if placed else "rejected"
        result_json = {"status": status, "retcode": retcode, "comment": str(result.comment), "order": int(result.order), "deal": int(result.deal), "idempotency_key": confirmed.idempotency_key}
    with DB_LOCK, db() as connection:
        connection.execute("UPDATE order_intents SET status = ?, result_json = ?, updated_at = ? WHERE idempotency_key = ?", (status, canonical_json(result_json), iso_now(), confirmed.idempotency_key))
        connection.commit()
    return result_json
