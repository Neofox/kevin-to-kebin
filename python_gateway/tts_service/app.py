from __future__ import annotations

import base64
import io
import os
import tempfile
from functools import lru_cache
from pathlib import Path
from typing import Any

import soundfile as sf
from fastapi import FastAPI, File, Form, HTTPException, UploadFile


app = FastAPI(title="Kebin Qwen TTS Service", version="0.1.0")


@app.get("/health")
def health() -> dict[str, Any]:
    return {
        "status": "ok",
        "model": tts_model_name(),
        "voice_design_model": voice_design_model_name(),
    }


@app.post("/v1/voice-clone")
async def voice_clone(
    reference_audio: UploadFile = File(...),
    reference_text: str = Form(...),
    text: str = Form(...),
    language: str | None = Form(default=None),
) -> dict[str, Any]:
    suffix = file_suffix(reference_audio.filename, reference_audio.content_type)
    payload = await reference_audio.read()

    if not payload:
        raise HTTPException(status_code=400, detail="reference_audio upload is empty")

    temp_path = write_temp_file(payload, suffix)

    try:
        model = get_tts_model()
        wavs, sample_rate = model.generate_voice_clone(
            text=text,
            language=language or detect_tts_language(text),
            ref_audio=temp_path,
            ref_text=reference_text,
        )

        audio_bytes = wav_to_bytes(wavs[0], sample_rate)
        return {
            "audio_base64": base64.b64encode(audio_bytes).decode("ascii"),
            "audio_extension": ".wav",
            "duration_ms": duration_ms_from_audio(wavs[0], sample_rate),
            "sample_rate": sample_rate,
        }
    except Exception as exc:  # pragma: no cover - runtime-only path
        raise HTTPException(status_code=500, detail=f"TTS inference failed: {exc}") from exc
    finally:
        Path(temp_path).unlink(missing_ok=True)


@app.post("/v1/voice-design")
async def voice_design(
    text: str = Form(...),
    instruct: str = Form(...),
    language: str | None = Form(default=None),
) -> dict[str, Any]:
    try:
        model = get_voice_design_model()
        wavs, sample_rate = model.generate_voice_design(
            text=text,
            language=language or detect_tts_language(text),
            instruct=instruct,
        )

        audio_bytes = wav_to_bytes(wavs[0], sample_rate)
        return {
            "audio_base64": base64.b64encode(audio_bytes).decode("ascii"),
            "audio_extension": ".wav",
            "duration_ms": duration_ms_from_audio(wavs[0], sample_rate),
            "sample_rate": sample_rate,
        }
    except Exception as exc:  # pragma: no cover - runtime-only path
        raise HTTPException(status_code=500, detail=f"Voice design failed: {exc}") from exc


@lru_cache(maxsize=1)
def get_tts_model() -> Any:
    from qwen_tts import Qwen3TTSModel

    return Qwen3TTSModel.from_pretrained(tts_model_name(), **load_kwargs())


@lru_cache(maxsize=1)
def get_voice_design_model() -> Any:
    from qwen_tts import Qwen3TTSModel

    return Qwen3TTSModel.from_pretrained(voice_design_model_name(), **load_kwargs())


def load_kwargs() -> dict[str, Any]:
    kwargs: dict[str, Any] = {}

    if device_map := os.getenv("QWEN_TTS_DEVICE_MAP"):
        kwargs["device_map"] = device_map

    if dtype := resolve_dtype(os.getenv("QWEN_TTS_DTYPE")):
        kwargs["dtype"] = dtype

    if attn := os.getenv("QWEN_TTS_ATTN_IMPLEMENTATION"):
        kwargs["attn_implementation"] = attn

    return kwargs


def resolve_dtype(value: str | None) -> Any:
    if not value:
        return None

    import torch

    mapping = {
        "bfloat16": torch.bfloat16,
        "float16": torch.float16,
        "float32": torch.float32,
    }

    if value not in mapping:
        raise RuntimeError(f"Unsupported dtype: {value}")

    return mapping[value]


def tts_model_name() -> str:
    return os.getenv("QWEN_TTS_MODEL", "Qwen/Qwen3-TTS-12Hz-1.7B-Base")


def voice_design_model_name() -> str:
    return os.getenv("QWEN_TTS_VOICE_DESIGN_MODEL", "Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign")


def write_temp_file(payload: bytes, suffix: str) -> str:
    with tempfile.NamedTemporaryFile(delete=False, suffix=suffix) as temp_file:
        temp_file.write(payload)
        return temp_file.name


def file_suffix(filename: str | None, content_type: str | None) -> str:
    if filename:
        suffix = Path(filename).suffix
        if suffix:
            return suffix

    by_type = {
        "audio/mp4": ".m4a",
        "audio/mpeg": ".mp3",
        "audio/wav": ".wav",
        "audio/webm": ".webm",
    }

    return by_type.get(content_type or "", ".wav")


def wav_to_bytes(waveform: Any, sample_rate: int) -> bytes:
    buffer = io.BytesIO()
    sf.write(buffer, waveform, sample_rate, format="WAV")
    return buffer.getvalue()


def duration_ms_from_audio(waveform: Any, sample_rate: int) -> int:
    return max(int((len(waveform) / sample_rate) * 1000), 1)


def detect_tts_language(text: str) -> str:
    if any("\uac00" <= char <= "\ud7a3" for char in text):
        return "Korean"

    if any("\u3040" <= char <= "\u30ff" for char in text):
        return "Japanese"

    if any("\u4e00" <= char <= "\u9fff" for char in text):
        return "Chinese"

    return "English"


if os.getenv("QWEN_TTS_EAGER_LOAD") == "true":
    @app.on_event("startup")
    def eager_load_models() -> None:
        get_tts_model()
        get_voice_design_model()
