"""Text typed on the wrong keyboard layout (Windows Arabic 101 vs US QWERTY).

Mirrors lib/core/utils/keyboard_layout_converter.dart: `pg,hkd` is «حلواني»
typed with the English layout active. Searches match the original query OR
its `layout_alternate`.
"""

from __future__ import annotations

import re
from typing import Optional

_LATIN_TO_ARABIC = {
    "`": "ذ", "q": "ض", "w": "ص", "e": "ث", "r": "ق", "t": "ف", "y": "غ",
    "u": "ع", "i": "ه", "o": "خ", "p": "ح", "[": "ج", "]": "د",
    "a": "ش", "s": "س", "d": "ي", "f": "ب", "g": "ل", "h": "ا", "j": "ت",
    "k": "ن", "l": "م", ";": "ك", "'": "ط",
    "z": "ئ", "x": "ء", "c": "ؤ", "v": "ر", "b": "لا", "n": "ى", "m": "ة",
    ",": "و", ".": "ز", "/": "ظ",
}

# Shifted keys that produce letters; other capitals fall back to unshifted.
_LATIN_SHIFT_TO_ARABIC = {
    "T": "لإ", "Y": "إ", "G": "لأ", "H": "أ", "B": "لآ", "N": "آ",
    "J": "ـ", "K": "،", "?": "؟",
}

_ARABIC_TO_LATIN = sorted(
    {
        **{v: k for k, v in _LATIN_TO_ARABIC.items()},
        "لإ": "t", "إ": "y", "لأ": "g", "أ": "h", "لآ": "b", "آ": "n",
        "،": ",", "؟": "?",
    }.items(),
    key=lambda kv: -len(kv[0]),
)

_ASCII_LETTER = re.compile(r"[A-Za-z]")
_ARABIC_LETTER = re.compile(r"[\u0621-\u064A]")


def latin_to_arabic(text: str) -> Optional[str]:
    if not _ASCII_LETTER.search(text) or _ARABIC_LETTER.search(text):
        return None
    out = []
    for ch in text:
        shifted = _LATIN_SHIFT_TO_ARABIC.get(ch)
        out.append(shifted if shifted is not None else _LATIN_TO_ARABIC.get(ch.lower(), ch))
    s = "".join(out)
    return None if s == text else s


def arabic_to_latin(text: str) -> Optional[str]:
    if not _ARABIC_LETTER.search(text) or _ASCII_LETTER.search(text):
        return None
    out = []
    i = 0
    while i < len(text):
        for src, dst in _ARABIC_TO_LATIN:
            if text.startswith(src, i):
                out.append(dst)
                i += len(src)
                break
        else:
            out.append(text[i])
            i += 1
    s = "".join(out)
    return None if s == text else s


def layout_alternate(query: object) -> Optional[str]:
    """Same keystrokes on the other layout, or None (numbers, mixed, 1 char)."""
    q = str(query or "").strip()
    if len(q) < 2:
        return None
    return latin_to_arabic(q) or arabic_to_latin(q)
