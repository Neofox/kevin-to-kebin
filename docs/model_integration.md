# Model Integration

The app now supports a real inference adapter at `Kebin.Inference.ServiceAdapter`.
It is off by default. The mock adapter remains the default so tests and local UI work stay stable until you opt in.

## Why the backend is split

The three model choices do not share one serving interface:

- Your MLX LLM is best served from LM Studio behind its local OpenAI-compatible chat API.
- Moonshine Voice is a Python ASR library optimized for live speech transcription.
- `Qwen/Qwen3-TTS` is a Gradio app around a Python TTS and voice-cloning pipeline.

Trying to load all of that directly inside Phoenix request handlers would be fragile and slow. The stable shape is:

1. Phoenix owns meetings, uploads, summaries, and generated artifacts.
2. A model service layer owns the heavy Python/ML runtimes.
3. Phoenix calls the model layer over HTTP with `Req`.

## Environment switch

Set:

```bash
export KEBIN_INFERENCE_ADAPTER=service
```

Without that, the app continues to use `Kebin.Inference.MockAdapter`.

## Service contract Phoenix expects

### LLM service

Configured by:

- `KEBIN_LLM_BASE_URL`
- `KEBIN_LLM_PATH`
- `KEBIN_LLM_MODEL`
- `KEBIN_LLM_API_KEY`

Phoenix calls an OpenAI-compatible chat completion endpoint:

```json
POST /chat/completions
{
  "model": "qwen3.5-4b-mlx",
  "messages": [
    {"role": "system", "content": "..."},
    {"role": "user", "content": "..."}
  ],
  "extra_body": {
    "chat_template_kwargs": {
      "enable_thinking": false
    }
  },
  "temperature": 0.2,
  "max_tokens": 900
}
```

That backend is used for:

- `translate_segment/2`
- `summarize/4`

The adapter requests structured JSON output and sets `extra_body.chat_template_kwargs.enable_thinking=false` so translation and summary responses do not leak reasoning text into the UI. It still strips accidental reasoning text from responses as a fallback.

Recommended local server:

```bash
LM Studio local server on http://127.0.0.1:1234
```

Point `KEBIN_LLM_BASE_URL` to `http://127.0.0.1:1234/v1` and set `KEBIN_LLM_MODEL=qwen3.5-4b-mlx`.

### ASR service

Configured by:

- `KEBIN_ASR_BASE_URL`
- `KEBIN_ASR_PATH`
- `KEBIN_ASR_API_KEY`

Phoenix sends multipart audio chunks:

- field `audio`: uploaded chunk bytes
- field `meeting_id`: current meeting id
- field `duration_ms`: chunk duration
- field `language`: the meeting's configured speech-recognition language, defaulting to English

Expected JSON response:

```json
{
  "text": "transcribed text"
}
```

or

```json
{
  "segments": [{"text": "transcribed text"}]
}
```

Suggested implementation:

- Run the Moonshine ASR service in `python_gateway/asr_service/`.
- Expose a thin HTTP endpoint that accepts audio uploads and returns normalized JSON in the format above.
- If you want better accuracy, buffer multiple recorder chunks before inference instead of transcribing every 1.8s fragment.

Moonshine note:

- English models are MIT-licensed.
- Non-English models, including Korean, use the Moonshine Community License.

### TTS service

Configured by:

- `KEBIN_TTS_BASE_URL`
- `KEBIN_TTS_PATH`
- `KEBIN_TTS_API_KEY`

Phoenix sends multipart form data:

- field `reference_audio`: saved uploaded voice sample
- field `reference_text`: transcript for the reference sample
- field `text`: text to synthesize
- field `language`: Phoenix sends a best-effort language hint inferred from the text

Expected JSON response:

```json
{
  "audio_base64": "<base64 wav/mp3 bytes>",
  "audio_extension": ".wav",
  "duration_ms": 4200
}
```

Phoenix writes the returned audio into `priv/static/generated_audio` and keeps the existing replay UI unchanged.

## Python services

The repo now includes two FastAPI services:

- `python_gateway/asr_service/app.py`
- `python_gateway/tts_service/app.py`

- `POST /v1/transcriptions`
- `POST /v1/voice-clone`
- `POST /v1/voice-design`
- `GET /health` on each service

Setup details are in `python_gateway/README.md`.

Default local ports:

- ASR: `http://127.0.0.1:8091`
- TTS: `http://127.0.0.1:8092`

## Suggested deployment shape

For production, do not depend on the public Hugging Face Spaces URLs directly. They are demos, not a stable private backend.

Use this split instead:

1. Serve MLX locally on the same Mac or on an Apple Silicon worker.
2. Run separate Python services for ASR and TTS so their incompatible Python dependencies stay isolated.
3. Point Phoenix at those endpoints using the `KEBIN_*` env vars above.

That keeps the Elixir app simple and lets you replace model implementations later without rewriting meeting logic.
