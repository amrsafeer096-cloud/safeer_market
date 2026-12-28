"""Offline staff login against the mirrored `staff` rows + signed hub tokens."""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import secrets
import time
from typing import Any, Optional

from .db import HubDB

TOKEN_TTL_SECONDS = 16 * 3600

# Same mapping as public._staff_normalize_role.
_ROLE_MAP = {
    "admin": "admin",
    "taker": "taker",
    "cashier": "taker",
    "preparer": "preparer",
    "warehouse": "preparer",
    "driver": "driver",
    "delivery": "driver",
}

# Mirrors public.staff_permission_catalog() for the admin "all flags" case.
ADMIN_ALL = "__all__"


class LoginError(Exception):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


def normalize_role(raw: Any) -> Optional[str]:
    return _ROLE_MAP.get(str(raw or "").strip().lower())


def password_matches(password: str, stored_hash: Optional[str]) -> bool:
    """pgcrypto crypt(bf) hashes are standard bcrypt ($2a$ / $2b$)."""
    if not password or not stored_hash:
        return False
    try:
        import bcrypt
    except ImportError as exc:  # pragma: no cover - install check
        raise LoginError("server", "bcrypt غير مثبت على جهاز الهب") from exc
    h = stored_hash.encode("utf-8")
    if h.startswith(b"$2y$"):
        h = b"$2b$" + h[4:]
    try:
        return bcrypt.checkpw(password.encode("utf-8"), h)
    except ValueError:
        return False


# Same list as `public.staff_permission_catalog()`; unknown keys are dropped
# exactly like `public.staff_member_permissions`.
STAFF_PERMISSION_CATALOG = frozenset(
    {
        "can_receive_orders", "can_edit_orders", "can_cancel_orders",
        "can_set_delivery_fee", "can_view_order_status", "can_search_orders",
        "can_change_preparer", "can_hold_order", "can_send_substitutes",
        "can_add_order_items", "can_manage_products",
        "can_manage_promotions", "can_approve_promotions",
        "can_manage_magazines", "can_manage_support",
        "can_send_notifications", "can_view_reports", "can_export_reports",
        "can_access_system_admin", "can_manage_staff_permissions",
        "receive_orders", "order_status", "search_orders", "view_reports",
        "export_reports", "manage_system", "manage_products", "manage_magazines",
        "manage_support", "send_notifications", "approve_subscriptions",
        "manage_customers", "delete_customers", "manage_preparers",
        "manage_drivers", "manage_users", "manage_zones", "start_prep",
        "finish_prep", "assign_driver", "cancel_order", "send_alternatives",
        "edit_orders", "can_switch_order",
    }
)


def permission_keys(row: dict[str, Any]) -> list[str]:
    """Mirror of `public.staff_member_permissions` for the offline login.

    Admin → every flag (expanded by the client). Otherwise exactly the saved
    `staff.permissions` keys — never role defaults.
    """
    if normalize_role(row.get("role")) == "admin":
        return [ADMIN_ALL]
    if not row.get("permissions_set"):
        return []
    try:
        raw = json.loads(row.get("permissions_json") or "[]")
    except ValueError:
        return []
    if isinstance(raw, list):
        keys = {str(x) for x in raw}
    elif isinstance(raw, dict):
        keys = {str(k) for k, v in raw.items() if str(v).lower() in ("true", "t", "1")}
    else:
        return []
    return sorted(keys & STAFF_PERMISSION_CATALOG)


def authenticate(db: HubDB, username: str, password: str) -> dict[str, Any]:
    user = (username or "").strip().lower()
    if not user or not password:
        raise LoginError("invalid_credentials", "اسم المستخدم أو كلمة المرور غير صحيحة")
    rows = db.query("SELECT * FROM staff WHERE username_lower = ? LIMIT 1", (user,))
    if not rows or not password_matches(password, rows[0].get("password_hash")):
        raise LoginError("invalid_credentials", "اسم المستخدم أو كلمة المرور غير صحيحة")
    row = rows[0]
    if row.get("is_active") == 0 or row.get("profile_disabled") == 1:
        raise LoginError("account_disabled", "هذا الحساب معطّل، تواصل مع الإدارة")
    return {
        "id": row["id"],
        "name": row.get("name") or "",
        "role": normalize_role(row.get("role")) or "",
        "phone": row.get("phone"),
        "username": row.get("username") or username.strip(),
        "profile_id": row.get("profile_id"),
        "permissions": permission_keys(row),
    }


class TokenSigner:
    def __init__(self, db: HubDB, configured_secret: str) -> None:
        secret = configured_secret or db.get_state("hub_session_secret")
        if not secret:
            secret = secrets.token_urlsafe(48)
            db.set_state("hub_session_secret", secret)
        self._key = secret.encode("utf-8")

    def issue(self, staff: dict[str, Any]) -> str:
        body = {
            "sid": staff["id"],
            "name": staff.get("name"),
            "role": staff.get("role"),
            "exp": int(time.time()) + TOKEN_TTL_SECONDS,
        }
        raw = base64.urlsafe_b64encode(
            json.dumps(body, ensure_ascii=False).encode("utf-8")
        ).decode("ascii")
        sig = hmac.new(self._key, raw.encode("ascii"), hashlib.sha256).hexdigest()
        return f"{raw}.{sig}"

    def verify(self, token: Optional[str]) -> Optional[dict[str, Any]]:
        if not token or "." not in token:
            return None
        raw, sig = token.rsplit(".", 1)
        want = hmac.new(self._key, raw.encode("ascii"), hashlib.sha256).hexdigest()
        if not hmac.compare_digest(sig, want):
            return None
        try:
            body = json.loads(base64.urlsafe_b64decode(raw.encode("ascii")))
        except ValueError:
            return None
        if int(body.get("exp") or 0) < time.time():
            return None
        return body
