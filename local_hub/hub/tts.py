"""Optional Egyptian neural TTS. Missing edge-tts never crashes the hub."""

from __future__ import annotations

import asyncio
from collections import OrderedDict
from typing import Optional

_CACHE: OrderedDict[tuple[str, str], bytes] = OrderedDict()
_CACHE_LIMIT = 64
_MAX_CHARS = 240
_TIMEOUT = 3.0

try:
    import edge_tts  # type: ignore
except Exception:  # pragma: no cover - optional dependency
    edge_tts = None


def tts_available() -> bool:
    return edge_tts is not None


def _remember(key: tuple[str, str], audio: bytes) -> None:
    _CACHE[key] = audio
    _CACHE.move_to_end(key)
    while len(_CACHE) > _CACHE_LIMIT:
        _CACHE.popitem(last=False)


async def synthesize(text: str, voice: str = "ar-EG-ShakirNeural") -> Optional[bytes]:
    """Return MP3 bytes, or None when TTS is unavailable / times out."""
    if edge_tts is None:
        return None
    clean = " ".join((text or "").split())
    if not clean or len(clean) > _MAX_CHARS:
        return None
    voice_name = (voice or "ar-EG-ShakirNeural").strip() or "ar-EG-ShakirNeural"
    key = (voice_name, clean)
    cached = _CACHE.get(key)
    if cached is not None:
        _CACHE.move_to_end(key)
        return cached

    async def _run() -> bytes:
        communicate = edge_tts.Communicate(clean, voice_name)
        chunks: list[bytes] = []
        async for chunk in communicate.stream():
            if chunk.get("type") == "audio" and chunk.get("data"):
                chunks.append(chunk["data"])
        return b"".join(chunks)

    try:
        audio = await asyncio.wait_for(_run(), timeout=_TIMEOUT)
    except Exception:
        return None
    if not audio:
        return None
    _remember(key, audio)
    return audio
