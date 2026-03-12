# ASR Service

```bash
cd python_gateway/asr_service
uv venv .venv
source .venv/bin/activate
uv pip install -e .
uvicorn app:app --host 127.0.0.1 --port 8091
```

Incoming browser chunks are transcoded to mono 16 kHz WAV with `ffmpeg` when needed before they are passed to `qwen-asr`.

Health checks:

```bash
curl http://127.0.0.1:8091/health
curl "http://127.0.0.1:8091/health?check_model=true"
```

Optional env vars:

- `QWEN_ASR_MODEL`
- `QWEN_ASR_LANGUAGE`
- `QWEN_ASR_DEVICE_MAP`
- `QWEN_ASR_DTYPE`
- `QWEN_ASR_ATTN_IMPLEMENTATION`
- `QWEN_ASR_MAX_INFERENCE_BATCH_SIZE`
- `QWEN_ASR_MAX_NEW_TOKENS`
- `QWEN_ASR_EAGER_LOAD=true`
- `QWEN_ASR_LOG_LEVEL=DEBUG`
