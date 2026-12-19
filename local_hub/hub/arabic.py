"""Arabic / phone normalization shared by the mirror and the search API."""

from __future__ import annotations

import re

_DIGITS = str.maketrans(
    "٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹",
    "01234567890123456789",
)
_LETTERS = str.maketrans(
    {
        "أ": "ا",
        "إ": "ا",
        "آ": "ا",
        "ٱ": "ا",
        "ى": "ي",
        "ئ": "ي",
        "ؤ": "و",
        "ة": "ه",
        "ـ": None,  # tatweel
    }
)
_DIACRITICS = re.compile(r"[\u0610-\u061A\u064B-\u065F\u0670\u06D6-\u06ED]")
_SPACES = re.compile(r"\s+")
_NON_DIGIT = re.compile(r"\D")


def normalize_ar(text: object) -> str:
    """Lowercase, unify alef/yaa/taa-marbuta, drop diacritics, ASCII digits."""
    if text is None:
        return ""
    s = str(text).translate(_DIGITS)
    s = _DIACRITICS.sub("", s).translate(_LETTERS).lower()
    return _SPACES.sub(" ", s).strip()


def phone_digits(raw: object) -> str:
    """Egyptian mobile → local `01…` digits (handles +20 / 0020 / Arabic digits)."""
    if raw is None:
        return ""
    d = _NON_DIGIT.sub("", str(raw).translate(_DIGITS))
    if d.startswith("0020"):
        d = "0" + d[4:]
    elif d.startswith("20") and len(d) == 12:
        d = "0" + d[2:]
    elif len(d) == 10 and d.startswith("1"):
        d = "0" + d
    return d


def search_tokens(query: object) -> list[str]:
    """Normalized words; phone-looking tokens also yield their local form."""
    out: list[str] = []
    for tok in normalize_ar(query).split(" "):
        if not tok:
            continue
        if tok.isdigit() or re.fullmatch(r"[\d+()-]+", tok):
            tok = phone_digits(tok) or tok
        out.append(tok)
    return out


def build_search_text(*parts: object) -> str:
    """One normalized haystack (name + phones + street …) for LIKE / FTS."""
    chunks: list[str] = []
    for part in parts:
        if part is None:
            continue
        norm = normalize_ar(part)
        if not norm:
            continue
        chunks.append(norm)
        digits = phone_digits(part)
        if len(digits) >= 6 and digits != norm:
            chunks.append(digits)
    return " | ".join(chunks)
