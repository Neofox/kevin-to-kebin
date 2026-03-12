from __future__ import annotations

import logging
import os
import platform
import shutil
import subprocess
import tempfile
from functools import lru_cache
from importlib.metadata import PackageNotFoundError, version as package_version
from pathlib import Path
from typing import Any

from fastapi import FastAPI, File, Form, HTTPException, Query, UploadFile


app = FastAPI(title="Kebin Qwen ASR Service", version="0.1.0")
logger = logging.getLogger("kebin.asr_service")
LANGUAGE_ALIASES = {
    "ar": "Arabic",
    "cantonese": "Cantonese",
    "de": "German",
    "en": "English",
    "es": "Spanish",
    "fr": "French",
    "hi": "Hindi",
    "id": "Indonesian",
    "it": "Italian",
    "ja": "Japanese",
    "ko": "Korean",
    "ms": "Malay",
    "nl": "Dutch",
    "pt": "Portuguese",
    "ru": "Russian",
    "sv": "Swedish",
    "th": "Thai",
    "tr": "Turkish",
    "vi": "Vietnamese",
    "zh": "Chinese",
}

if not logger.handlers:
    logging.basicConfig(
        level=os.getenv("QWEN_ASR_LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s [%(name)s] %(message)s",
    )


@app.get("/health")
def health(check_model: bool = Query(default=False)) -> dict[str, Any]:
    payload = {
        "status": "ok",
        "model": asr_model_name(),
        "default_language": asr_language(),
        "python_version": platform.python_version(),
        "ffmpeg": ffmpeg_info(),
        "qwen_asr_version": installed_version("qwen-asr"),
        "model_loaded": model_loaded(),
    }

    if check_model:
        try:
            get_asr_model()
            payload["model_check"] = {"ok": True}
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
    requested_language = normalize_asr_language(language or asr_language())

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

    logger.info(
        "audio prepared input_path=%s decoded_path=%s converted=%s ffmpeg_used=%s",
        temp_path,
        decoded_path,
        conversion["converted"],
        conversion["ffmpeg_used"],
    )

    try:
        model = get_asr_model()
        result = model.transcribe(audio=decoded_path, language=requested_language)

        response = {
            "text": transcription_text(result),
            "language": transcription_language(result),
            "meeting_id": meeting_id,
            "duration_ms": duration_ms,
        }

        logger.info(
            "transcription completed meeting_id=%s text_len=%s detected_language=%s",
            meeting_id,
            len(response["text"]),
            response["language"],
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


@lru_cache(maxsize=1)
def get_asr_model() -> Any:
    from qwen_asr import Qwen3ASRModel

    logger.info("loading ASR model model=%s kwargs=%s", asr_model_name(), load_kwargs())
    return Qwen3ASRModel.from_pretrained(asr_model_name(), **load_kwargs())


def load_kwargs() -> dict[str, Any]:
    kwargs: dict[str, Any] = {}

    if device_map := os.getenv("QWEN_ASR_DEVICE_MAP"):
        kwargs["device_map"] = device_map

    if dtype := resolve_dtype(os.getenv("QWEN_ASR_DTYPE")):
        kwargs["dtype"] = dtype

    if attn := os.getenv("QWEN_ASR_ATTN_IMPLEMENTATION"):
        kwargs["attn_implementation"] = attn

    if batch_size := os.getenv("QWEN_ASR_MAX_INFERENCE_BATCH_SIZE"):
        kwargs["max_inference_batch_size"] = int(batch_size)

    if max_new_tokens := os.getenv("QWEN_ASR_MAX_NEW_TOKENS"):
        kwargs["max_new_tokens"] = int(max_new_tokens)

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


def asr_model_name() -> str:
    return os.getenv("QWEN_ASR_MODEL", "Qwen/Qwen3-ASR-1.7B")


def asr_language() -> str | None:
    value = os.getenv("QWEN_ASR_LANGUAGE")
    return normalize_asr_language(value)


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

    if suffix == ".wav":
        return path, {"converted": False, "ffmpeg_used": False}

    ffmpeg = shutil.which("ffmpeg")

    if ffmpeg is None:
        logger.warning("ffmpeg not found, passing original audio through suffix=%s path=%s", suffix, path)
        return path, {"converted": False, "ffmpeg_used": False}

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

        return output_path, {"converted": True, "ffmpeg_used": True}
    except subprocess.CalledProcessError as exc:
        logger.error(
            "ffmpeg conversion failed path=%s stderr=%s",
            path,
            truncate_text(exc.stderr),
        )
        Path(output_path).unlink(missing_ok=True)
        return path, {"converted": False, "ffmpeg_used": True}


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


def transcription_text(result: Any) -> str:
    item = result[0] if isinstance(result, list) else result

    if isinstance(item, dict):
        value = item.get("text")
    else:
        value = getattr(item, "text", None)

    return value or ""


def transcription_language(result: Any) -> str | None:
    item = result[0] if isinstance(result, list) else result

    if isinstance(item, dict):
        return item.get("language")

    return getattr(item, "language", None)


def normalize_asr_language(language: str | None) -> str | None:
    if not language:
        return None

    value = language.strip()

    if not value:
        return None

    return LANGUAGE_ALIASES.get(value.lower(), value)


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


if os.getenv("QWEN_ASR_EAGER_LOAD") == "true":
    @app.on_event("startup")
    def eager_load_model() -> None:
        get_asr_model()
