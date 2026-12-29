"""Weighted-item classification, matching sync_direct.py and the Flutter helper."""

from __future__ import annotations

import re
from typing import Any

WEIGHT_UNIT_CODES = {"2001"}
WEIGHT_UNITS = {
    "وزن", "بالوزن", "الوزن", "كيلو", "كجم", "كيلوجرام", "كيلوغرام",
    "kg", "kgs", "kilo", "kilogram",
}
SCALE_BARCODE_RE = re.compile(r"^23\d{5}00000\d$")
# Whole words only: «ثاوزند» and «فروزن» contain «وزن» but are piece items.
WEIGHTED_NAME_RE = re.compile(
    r'(?:^|[\s\-/(),.+])(?:وزن|بالوزن|سائب|سايب)(?:$|[\s\-/(),.+])'
)
_CARTON_RE = re.compile(r"^ك\s*[*×xX]\s*(\d+)$")


def is_weight_unit(unit: Any, unit_code: Any = None) -> bool:
    if unit_code is not None and str(unit_code).strip() in WEIGHT_UNIT_CODES:
        return True
    return str(unit or "").strip().lower() in WEIGHT_UNITS


def is_scale_barcode(barcode: Any) -> bool:
    return bool(SCALE_BARCODE_RE.match(str(barcode or "").strip()))


def is_weighted_product_name(name: Any) -> bool:
    return bool(WEIGHTED_NAME_RE.search(str(name or "")))


def is_weighted_item(
    name: Any,
    *,
    barcode: Any = None,
    unit: Any = None,
    unit_code: Any = None,
    pieces: Any = 1,
    flagged: bool | None = None,
) -> bool:
    """``flagged`` is the synced ``is_weight_based``; the name is only a
    fallback when that flag is unknown."""
    try:
        pack = int(float(pieces or 1))
    except (TypeError, ValueError):
        pack = 1
    carton = _CARTON_RE.match(str(unit or "").strip())
    if pack > 1 or (carton and int(carton.group(1)) > 1):
        return False
    if flagged or is_weight_unit(unit, unit_code) or is_scale_barcode(barcode):
        return True
    if flagged is False:
        return False
    return is_weighted_product_name(name)


def product_is_weighted(product: dict[str, Any]) -> bool:
    flag = product.get("is_weight_based")
    return is_weighted_item(
        product.get("name"),
        barcode=product.get("barcode"),
        unit=product.get("unit"),
        pieces=product.get("pieces"),
        flagged=None if flag is None else bool(flag),
    )
