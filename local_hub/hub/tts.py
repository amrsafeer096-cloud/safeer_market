"""Male neural TTS with a permanent on-disk MP3 cache.

Missing edge-tts or a missing ElevenLabs key never crashes the hub.
"""

from __future__ import annotations

import asyncio
import hashlib
import os
from pathlib import Path
from typing import Optional

import httpx

HUB_ROOT = Path(__file__).resolve().parent.parent
CACHE_DIR = HUB_ROOT / "tts_cache"
_MAX_CHARS = 240
_EDGE_TIMEOUT = 3.0
_ELEVEN_TIMEOUT = 8.0
DEFAULT_EDGE_VOICE = "ar-EG-ShakirNeural"
DEFAULT_ELEVEN_VOICE = "j8wyJ8v7bFg37O0sIkVe"

try:
    import edge_tts  # type: ignore
except Exception:  # pragma: no cover - optional dependency
    edge_tts = None


def tts_available() -> bool:
    return edge_tts is not None


def elevenlabs_configured() -> bool:
    return bool(os.environ.get("ELEVENLABS_API_KEY", "").strip())


def _cache_path(engine: str, voice: str, model: str, text: str) -> Path:
    digest = hashlib.sha256(
        f"{engine}|{voice}|{model}|{text}".encode("utf-8")
    ).hexdigest()
    return CACHE_DIR / f"{digest}.mp3"


def _read_cache(path: Path) -> Optional[bytes]:
    try:
        if path.is_file() and path.stat().st_size >= 32:
            return path.read_bytes()
    except OSError:
        return None
    return None


def _write_cache(path: Path, audio: bytes) -> None:
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_bytes(audio)
        tmp.replace(path)
    except OSError:
        pass


def _clean(text: str) -> str:
    return " ".join((text or "").split())


async def synthesize(text: str, voice: str = DEFAULT_EDGE_VOICE) -> Optional[bytes]:
    """Return cached or freshly generated Edge MP3 bytes."""
    clean = _clean(text)
    if not clean or len(clean) > _MAX_CHARS:
        return None
    voice_name = (voice or DEFAULT_EDGE_VOICE).strip() or DEFAULT_EDGE_VOICE
    # Male Egyptian only for the free hub voice.
    if voice_name != DEFAULT_EDGE_VOICE:
        voice_name = DEFAULT_EDGE_VOICE
    path = _cache_path("edge", voice_name, "", clean)
    cached = _read_cache(path)
    if cached is not None:
        return cached
    if edge_tts is None:
        return None

    async def _run() -> bytes:
        communicate = edge_tts.Communicate(clean, voice_name)
        chunks: list[bytes] = []
        async for chunk in communicate.stream():
            if chunk.get("type") == "audio" and chunk.get("data"):
                chunks.append(chunk["data"])
        return b"".join(chunks)

    try:
        audio = await asyncio.wait_for(_run(), timeout=_EDGE_TIMEOUT)
    except Exception:
        return None
    if not audio:
        return None
    _write_cache(path, audio)
    return audio


async def synthesize_elevenlabs(
    text: str,
    voice_id: str = DEFAULT_ELEVEN_VOICE,
    model_id: str = "eleven_flash_v2_5",
) -> Optional[bytes]:
    """Proxy ElevenLabs so every LAN device shares one key and one disk cache."""
    clean = _clean(text)
    if not clean or len(clean) > _MAX_CHARS:
        return None
    voice = (voice_id or DEFAULT_ELEVEN_VOICE).strip() or DEFAULT_ELEVEN_VOICE
    model = (model_id or "eleven_flash_v2_5").strip() or "eleven_flash_v2_5"
    if model not in ("eleven_flash_v2_5", "eleven_multilingual_v2"):
        model = "eleven_flash_v2_5"
    path = _cache_path("eleven", voice, model, clean)
    cached = _read_cache(path)
    if cached is not None:
        return cached
    api_key = os.environ.get("ELEVENLABS_API_KEY", "").strip()
    if not api_key:
        return None

    url = f"https://api.elevenlabs.io/v1/text-to-speech/{voice}"
    payload = {
        "text": clean,
        "model_id": model,
        "voice_settings": {
            "stability": 0.55,
            "similarity_boost": 0.78,
            "style": 0.2,
            "use_speaker_boost": True,
        },
    }
    try:
        async with httpx.AsyncClient(timeout=_ELEVEN_TIMEOUT) as client:
            response = await client.post(
                url,
                headers={
                    "xi-api-key": api_key,
                    "Content-Type": "application/json",
                    "Accept": "audio/mpeg",
                },
                json=payload,
            )
    except Exception:
        return None
    if response.status_code >= 400 or not response.content:
        return None
    _write_cache(path, response.content)
    return response.content
