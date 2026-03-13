# ASR Service

```bash
cd python_gateway/asr_service
uv venv .venv
source .venv/bin/activate
uv pip install -e .
uvicorn app:app --host 127.0.0.1 --port 8091
```

Incoming browser chunks are transcoded to mono 16 kHz WAV with `ffmpeg` when needed before they are passed to Moonshine.

Health checks:

```bash
curl http://127.0.0.1:8091/health
curl "http://127.0.0.1:8091/health?check_model=true"
```

Optional env vars:

- `MOONSHINE_LANGUAGE`
- `MOONSHINE_MODEL_ARCH`
- `MOONSHINE_MAX_TOKENS_PER_SECOND`
- `MOONSHINE_EAGER_LOAD=true`
- `MOONSHINE_LOG_LEVEL=DEBUG`

Notes:

- English models are MIT-licensed.
- Non-English Moonshine models, including Korean, are distributed under the Moonshine Community License.
