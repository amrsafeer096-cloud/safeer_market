"""Arabic / phone normalization shared by the mirror and the search API."""

from __future__ import annotations

import re

from .keyboard_layout import layout_alternate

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


_NON_WORD = re.compile(r"[^0-9a-z\u0600-\u06FF]+")

# Core Egyptian retail synonyms. Terms are compared after normalize_arabic_search.
_SYNONYM_GROUPS: tuple[tuple[str, ...], ...] = (
    ("طعمية", "طعميه", "فلافل"),
    ("لبن", "حليب", "ميلك", "milk"),
    ("جبنة رومي", "جبنة تركي", "رومي", "تركي"),
    ("جبنة", "جبن", "تشيز", "cheese"),
    ("شوكولاتة", "شيكولاتة", "شكولاتة", "شوكولاته", "شيكولاته", "شكولاته", "chocolate"),
    ("بامية", "باميه", "باميا"),
    ("لافييل", "لافيل", "lavieille", "la vieille"),
    ("بطاطس", "بطاطا", "potato"),
    ("تونة", "تونا", "tuna"),
    ("زبادي", "يوغرت", "yogurt"),
    ("فراخ", "دجاج", "chicken"),
    ("شيبسي", "شيبس", "chipsy"),
    ("نوتيلا", "نوتيللا", "nutella"),
    ("بيبسي", "ببسي", "pepsi"),
)


def normalize_arabic_search(text: object) -> str:
    """Same rules as public.normalize_arabic_search: collapse repeated letters, keep digits."""
    base = normalize_ar(text)
    if not base:
        return ""
    spaced = _NON_WORD.sub(" ", base)
    out: list[str] = []
    prev = ""
    for ch in spaced:
        if ch == prev and ch != " " and not ch.isdigit():
            continue
        out.append(ch)
        prev = ch
    return _SPACES.sub(" ", "".join(out)).strip()


def search_synonyms(query: object) -> list[str]:
    needle = normalize_arabic_search(query)
    if not needle:
        return []
    hits: list[str] = []
    for group in _SYNONYM_GROUPS:
        normalized = [normalize_arabic_search(term) for term in group]
        if any(term == needle or needle in term or term in needle for term in normalized):
            hits.extend(term for term in normalized if term and term != needle)
    return hits


def arabic_phonetic_key(text: object) -> str:
    return (
        normalize_arabic_search(text)
        .replace("ط", "ت")
        .replace("ص", "س")
        .replace("ض", "د")
        .replace("ذ", "ز")
        .replace("ظ", "ز")
    )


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


def search_token_groups(query: object, max_tokens: int = 6) -> list[list[str]]:
    """Tokens of [query] and, when it looks typed on the wrong keyboard
    layout, of its alternate («pg,hkd» → «حلواني»). Match any one group."""
    groups = [search_tokens(query)[:max_tokens]]
    alt = layout_alternate(query)
    if alt:
        alt_tokens = search_tokens(alt)[:max_tokens]
        if alt_tokens and alt_tokens != groups[0]:
            groups.append(alt_tokens)
    return [g for g in groups if g]


def like_any_group(column: str, groups: list[list[str]]) -> tuple[str, list[str]]:
    """`((col LIKE ? AND col LIKE ?) OR (col LIKE ?))` for [search_token_groups]."""
    parts: list[str] = []
    params: list[str] = []
    for group in groups:
        parts.append("(" + " AND ".join(f"{column} LIKE ?" for _ in group) + ")")
        params.extend(f"%{tok}%" for tok in group)
    return "(" + " OR ".join(parts) + ")", params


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
