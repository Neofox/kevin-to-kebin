from __future__ import annotations

import logging
import os
import platform
import shutil
import subprocess
import tempfile
import wave
from functools import lru_cache
from importlib.metadata import PackageNotFoundError, version as package_version
from pathlib import Path
from typing import Any

from fastapi import FastAPI, File, Form, HTTPException, Query, UploadFile
from moonshine_voice import Transcriber, get_model_for_language, supported_languages
from moonshine_voice.moonshine_api import (
    ModelArch,
    model_arch_to_string,
    string_to_model_arch,
)
from moonshine_voice.utils import load_wav_file


app = FastAPI(title="Kebin Moonshine ASR Service", version="0.2.0")
logger = logging.getLogger("kebin.asr_service")
LANGUAGE_ALIASES = {
    "ar": "ar",
    "arabic": "ar",
    "de": "de",
    "en": "en",
    "english": "en",
    "es": "es",
    "spanish": "es",
    "fr": "fr",
    "hi": "hi",
    "id": "id",
    "it": "it",
    "ja": "ja",
    "japanese": "ja",
    "ko": "ko",
    "korean": "ko",
    "pt": "pt",
    "uk": "uk",
    "ukrainian": "uk",
    "vi": "vi",
    "vietnamese": "vi",
    "zh": "zh",
    "chinese": "zh",
}
DEFAULT_NON_LATIN_MAX_TOKENS_PER_SECOND = 13.0

def env(*keys: str) -> str | None:
    for key in keys:
        value = os.getenv(key)
        if value not in [None, ""]:
            return value

    return None


def log_level() -> str:
    return env("MOONSHINE_LOG_LEVEL", "QWEN_ASR_LOG_LEVEL") or "INFO"


if not logger.handlers:
    logging.basicConfig(
        level=log_level(),
        format="%(asctime)s %(levelname)s [%(name)s] %(message)s",
    )


@app.get("/health")
def health(check_model: bool = Query(default=False)) -> dict[str, Any]:
    payload = {
        "status": "ok",
        "default_language": asr_language(),
        "model_arch": configured_model_arch_name(),
        "model_loaded": model_loaded(),
        "moonshine_voice_version": installed_version("moonshine-voice"),
        "python_version": platform.python_version(),
        "ffmpeg": ffmpeg_info(),
        "supported_languages": supported_languages(),
    }

    if check_model:
        try:
            model = get_asr_model(asr_language() or "en")
            payload["model_check"] = {
                "ok": True,
                "language": model["language"],
                "model_arch": model["model_arch"],
                "model_path": model["model_path"],
            }
        except Exception as exc:  # pragma: no cover - runtime-only path
            logger.exception("ASR model health check failed")
            payload["status"] = "degraded"
            payload["model_check"] = {
                "ok": False,
                "error": str(exc),
                "error_type": type(exc).__name__,
            }

    return payload


@app.post("/v1/transcriptions")
async def transcriptions(
    audio: UploadFile = File(...),
    meeting_id: str | None = Form(default=None),
    duration_ms: int | None = Form(default=None),
    language: str | None = Form(default=None),
) -> dict[str, Any]:
    normalized_content_type = normalize_content_type(audio.content_type)
    suffix = file_suffix(audio.filename, normalized_content_type)
    payload = await audio.read()
    requested_language = normalize_asr_language(language or asr_language() or "en")

    if not payload:
        raise HTTPException(status_code=400, detail="audio upload is empty")

    logger.info(
        "transcription request received meeting_id=%s bytes=%s content_type=%s filename=%s language=%s",
        meeting_id,
        len(payload),
        normalized_content_type,
        audio.filename,
        requested_language,
    )

    temp_path = write_temp_file(payload, suffix)
    decoded_path, conversion = maybe_convert_to_wav(temp_path, normalized_content_type)
    decoded_audio = audio_debug_info(decoded_path)

    logger.info(
        "audio prepared input_path=%s decoded_path=%s converted=%s ffmpeg_used=%s conversion_reason=%s decoded_audio=%s",
        temp_path,
        decoded_path,
        conversion["converted"],
        conversion["ffmpeg_used"],
        conversion["reason"],
        decoded_audio,
    )

    try:
        model = get_asr_model(requested_language)
        audio_data, sample_rate = load_wav_file(decoded_path)
        transcript = model["transcriber"].transcribe_without_streaming(
            audio_data,
            sample_rate=sample_rate,
            flags=0,
        )

        segments = transcript_segments(transcript)
        text = " ".join(segment["text"] for segment in segments).strip()

        response = {
            "text": text,
            "language": requested_language,
            "meeting_id": meeting_id,
            "duration_ms": duration_ms,
            "segments": segments,
            "debug": {
                "converted": conversion["converted"],
                "conversion_reason": conversion["reason"],
                "decoded_audio": decoded_audio,
                "ffmpeg_used": conversion["ffmpeg_used"],
                "input_bytes": len(payload),
                "input_content_type": normalized_content_type,
                "model_arch": model["model_arch"],
                "model_path": model["model_path"],
                "transcriber_options": model["options"],
            },
        }

        logger.info(
            "transcription completed meeting_id=%s text_len=%s language=%s preview=%s",
            meeting_id,
            len(response["text"]),
            response["language"],
            truncate_text(response["text"], 120),
        )

        return response
    except Exception as exc:  # pragma: no cover - runtime-only path
        logger.exception(
            "ASR inference failed meeting_id=%s decoded_path=%s converted=%s",
            meeting_id,
            decoded_path,
            conversion["converted"],
        )
        raise HTTPException(
            status_code=500,
            detail={
                "message": f"ASR inference failed: {exc}",
                "error_type": type(exc).__name__,
                "converted": conversion["converted"],
                "ffmpeg_used": conversion["ffmpeg_used"],
            },
        ) from exc
    finally:
        Path(temp_path).unlink(missing_ok=True)
        if decoded_path != temp_path:
            Path(decoded_path).unlink(missing_ok=True)


@lru_cache(maxsize=8)
def get_asr_model(language: str) -> dict[str, Any]:
    normalized_language = normalize_asr_language(language or "en")
    requested_arch = configured_model_arch()
    model_path, resolved_arch = resolve_model_for_language(normalized_language, requested_arch)
    options = transcriber_options(normalized_language)

    logger.info(
        "loading Moonshine ASR language=%s requested_arch=%s resolved_arch=%s model_path=%s options=%s",
        normalized_language,
        configured_model_arch_name(),
        model_arch_to_string(resolved_arch),
        model_path,
        options,
    )

    return {
        "language": normalized_language,
        "model_arch": model_arch_to_string(resolved_arch),
        "model_path": model_path,
        "options": options,
        "transcriber": Transcriber(
            model_path=model_path,
            model_arch=resolved_arch,
            options=options or None,
        ),
    }


def resolve_model_for_language(
    language: str, requested_arch: ModelArch | None
) -> tuple[str, ModelArch]:
    try:
        return get_model_for_language(language, requested_arch)
    except ValueError:
        if requested_arch is None:
            raise

        logger.warning(
            "Moonshine arch %s is not available for language=%s, falling back to that language's default model",
            model_arch_to_string(requested_arch),
            language,
        )
        return get_model_for_language(language, None)


def transcriber_options(language: str) -> dict[str, Any]:
    options: dict[str, Any] = {}
    max_tokens_per_second = configured_max_tokens_per_second(language)

    if max_tokens_per_second is not None:
        options["max_tokens_per_second"] = max_tokens_per_second

    return options


def configured_max_tokens_per_second(language: str) -> float | None:
    configured = env("MOONSHINE_MAX_TOKENS_PER_SECOND", "QWEN_ASR_MAX_TOKENS_PER_SECOND")

    if configured:
        return float(configured)

    if language not in {"en", "es"}:
        return DEFAULT_NON_LATIN_MAX_TOKENS_PER_SECOND

    return None


def configured_model_arch() -> ModelArch | None:
    raw_value = env("MOONSHINE_MODEL_ARCH")

    if not raw_value:
        return None

    normalized = raw_value.strip().lower()

    try:
        if normalized.isdigit():
            return ModelArch(int(normalized))

        return string_to_model_arch(normalized)
    except Exception as exc:
        raise RuntimeError(f"Unsupported Moonshine model arch: {raw_value}") from exc


def configured_model_arch_name() -> str | None:
    model_arch = configured_model_arch()
    return None if model_arch is None else model_arch_to_string(model_arch)


def asr_language() -> str | None:
    value = env("MOONSHINE_LANGUAGE", "QWEN_ASR_LANGUAGE")
    return normalize_asr_language(value) if value else None


def write_temp_file(payload: bytes, suffix: str) -> str:
    with tempfile.NamedTemporaryFile(delete=False, suffix=suffix) as temp_file:
        temp_file.write(payload)
        return temp_file.name


def file_suffix(filename: str | None, content_type: str | None) -> str:
    if filename:
        suffix = Path(filename).suffix
        if suffix and suffix != ".bin":
            return suffix

    by_type = {
        "audio/mp4": ".m4a",
        "audio/mpeg": ".mp3",
        "audio/wav": ".wav",
        "audio/webm": ".webm",
    }

    return by_type.get(content_type or "", ".wav")


def maybe_convert_to_wav(path: str, content_type: str | None) -> tuple[str, dict[str, Any]]:
    suffix = Path(path).suffix.lower()

    if suffix == ".wav" and wav_matches_target(path):
        return path, {
            "converted": False,
            "ffmpeg_used": False,
            "reason": "already_normalized",
        }

    ffmpeg = shutil.which("ffmpeg")

    if ffmpeg is None:
        logger.warning(
            "ffmpeg not found, passing original audio through suffix=%s path=%s",
            suffix,
            path,
        )
        return path, {
            "converted": False,
            "ffmpeg_used": False,
            "reason": "ffmpeg_unavailable",
        }

    with tempfile.NamedTemporaryFile(delete=False, suffix=".wav") as output_file:
        output_path = output_file.name

    try:
        subprocess.run(
            [
                ffmpeg,
                "-y",
                *ffmpeg_input_args(content_type, suffix),
                "-i",
                path,
                "-ac",
                "1",
                "-ar",
                "16000",
                output_path,
            ],
            check=True,
            capture_output=True,
            text=True,
        )

        return output_path, {
            "converted": True,
            "ffmpeg_used": True,
            "reason": conversion_reason(suffix),
        }
    except subprocess.CalledProcessError as exc:
        logger.error(
            "ffmpeg conversion failed path=%s stderr=%s",
            path,
            truncate_text(exc.stderr),
        )
        Path(output_path).unlink(missing_ok=True)
        return path, {
            "converted": False,
            "ffmpeg_used": True,
            "reason": "ffmpeg_failed",
        }


def normalize_content_type(content_type: str | None) -> str | None:
    if not content_type:
        return None

    return content_type.split(";", 1)[0].strip()


def ffmpeg_input_args(content_type: str | None, suffix: str) -> list[str]:
    if content_type == "audio/webm" or suffix == ".webm":
        return ["-f", "webm"]

    if content_type == "audio/mp4" or suffix == ".m4a":
        return ["-f", "mp4"]

    return []


def transcript_segments(transcript: Any) -> list[dict[str, Any]]:
    segments: list[dict[str, Any]] = []

    for line in getattr(transcript, "lines", []):
        text = getattr(line, "text", "").strip()

        if not text:
            continue

        segments.append(
            {
                "text": text,
                "start_time": round(getattr(line, "start_time", 0.0), 3),
                "duration": round(getattr(line, "duration", 0.0), 3),
                "is_complete": bool(getattr(line, "is_complete", True)),
            }
        )

    return segments


def audio_debug_info(path: str) -> dict[str, Any]:
    payload: dict[str, Any] = {
        "suffix": Path(path).suffix.lower(),
        "size_bytes": Path(path).stat().st_size if Path(path).exists() else None,
    }

    if payload["suffix"] != ".wav":
        return payload

    try:
        with wave.open(path, "rb") as wav_file:
            frames = wav_file.getnframes()
            sample_rate = wav_file.getframerate()
            payload.update(
                {
                    "channels": wav_file.getnchannels(),
                    "compression": wav_file.getcomptype(),
                    "duration_ms": round((frames / sample_rate) * 1000) if sample_rate else None,
                    "frames": frames,
                    "sample_rate": sample_rate,
                    "sample_width_bytes": wav_file.getsampwidth(),
                }
            )
    except wave.Error as exc:
        payload["error"] = str(exc)

    return payload


def wav_matches_target(path: str) -> bool:
    info = audio_debug_info(path)

    return (
        info.get("channels") == 1
        and info.get("compression") == "NONE"
        and info.get("sample_rate") == 16000
        and info.get("sample_width_bytes") == 2
    )


def conversion_reason(suffix: str) -> str:
    if suffix == ".wav":
        return "wav_needs_normalization"

    return "container_transcode"


def normalize_asr_language(language: str | None) -> str:
    if not language:
        return "en"

    value = language.strip()

    if not value:
        return "en"

    normalized = LANGUAGE_ALIASES.get(value.lower(), value.lower())

    if normalized not in supported_languages():
        raise RuntimeError(
            f"Moonshine does not support language {language!r}. Supported languages: {supported_languages()}"
        )

    return normalized


def model_loaded() -> bool:
    return get_asr_model.cache_info().currsize > 0


def ffmpeg_info() -> dict[str, Any]:
    ffmpeg = shutil.which("ffmpeg")

    if ffmpeg is None:
        return {"available": False}

    try:
        completed = subprocess.run(
            [ffmpeg, "-version"],
            check=True,
            capture_output=True,
            text=True,
        )
        first_line = completed.stdout.splitlines()[0] if completed.stdout else "unknown"
    except Exception as exc:  # pragma: no cover - runtime-only path
        first_line = f"error: {exc}"

    return {
        "available": True,
        "path": ffmpeg,
        "version": first_line,
    }


def installed_version(package_name: str) -> str | None:
    try:
        return package_version(package_name)
    except PackageNotFoundError:
        return None


def truncate_text(value: str | None, max_chars: int = 400) -> str:
    if not value:
        return ""

    if len(value) <= max_chars:
        return value

    return value[:max_chars] + "..."


if env("MOONSHINE_EAGER_LOAD", "QWEN_ASR_EAGER_LOAD") == "true":

    @app.on_event("startup")
    def eager_load_model() -> None:
        get_asr_model(asr_language() or "en")
