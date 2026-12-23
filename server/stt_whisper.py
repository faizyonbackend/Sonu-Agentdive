"""Lazy-loaded local faster-whisper speech-to-text for Hindi & Hinglish on CPU."""

from __future__ import annotations

import threading
from typing import Any

from config import settings

_model_lock = threading.Lock()
_whisper_model: Any = None


def _get_model() -> Any:
    global _whisper_model
    if _whisper_model is not None:
        return _whisper_model
    with _model_lock:
        if _whisper_model is None:
            from faster_whisper import WhisperModel

            _whisper_model = WhisperModel(
                settings.whisper_model_size,
                device="cpu",
                compute_type=settings.whisper_compute_type,
                cpu_threads=settings.whisper_cpu_threads,
            )
    return _whisper_model


def transcribe_audio_file(file_path: str, language_hint: str | None = "hi") -> str:
    """
    Transcribe Hindi/Hinglish/English audio locally on Windows CPU.

    Uses initial_prompt to encourage natural Hinglish/Hindi recognition.
    """
    model = _get_model()
    segments, _ = model.transcribe(
        file_path,
        language=language_hint if language_hint in {"hi", "en"} else None,
        beam_size=2,
        vad_filter=True,
        initial_prompt="नमस्ते सोनू, WhatsApp kholo, Settings me Wi-Fi check karo.",
    )
    return " ".join(seg.text.strip() for seg in segments if seg.text.strip()).strip()
