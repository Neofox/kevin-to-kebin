# TTS Service

```bash
cd python_gateway/tts_service
uv venv .venv
source .venv/bin/activate
uv pip install -e .
uvicorn app:app --host 127.0.0.1 --port 8092
```

Optional env vars:

- `QWEN_TTS_MODEL`
- `QWEN_TTS_VOICE_DESIGN_MODEL`
- `QWEN_TTS_DEVICE_MAP`
- `QWEN_TTS_DTYPE`
- `QWEN_TTS_ATTN_IMPLEMENTATION`
- `QWEN_TTS_EAGER_LOAD=true`
