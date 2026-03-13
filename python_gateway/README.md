# Local Model Services

The repo now uses two separate Python services:

- `python_gateway/asr_service`
- `python_gateway/tts_service`

This is intentional. Moonshine ASR and Qwen TTS have very different runtime needs, so keeping them isolated makes setup and debugging simpler.

The Phoenix app should use:

```bash
export KEBIN_INFERENCE_ADAPTER=service
export KEBIN_LLM_BASE_URL=http://127.0.0.1:1234/v1
export KEBIN_LLM_MODEL=qwen3.5-4b-mlx
export KEBIN_ASR_BASE_URL=http://127.0.0.1:8091
export KEBIN_TTS_BASE_URL=http://127.0.0.1:8092
```

## ASR service

```bash
cd python_gateway/asr_service
uv venv .venv
source .venv/bin/activate
uv pip install -e .
uvicorn app:app --host 127.0.0.1 --port 8091
```

## TTS service

```bash
cd python_gateway/tts_service
uv venv .venv
source .venv/bin/activate
uv pip install -e .
uvicorn app:app --host 127.0.0.1 --port 8092
```

## Model env vars

### ASR

```bash
export MOONSHINE_LANGUAGE=en
export MOONSHINE_MODEL_ARCH=small-streaming
export MOONSHINE_EAGER_LOAD=true
```

### TTS

```bash
export QWEN_TTS_MODEL=Qwen/Qwen3-TTS-12Hz-1.7B-Base
export QWEN_TTS_VOICE_DESIGN_MODEL=Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign
export QWEN_TTS_DEVICE_MAP=auto
```

If LM Studio downloaded the models into local directories you want to reuse directly, set those env vars to the local paths instead of Hugging Face ids.

Moonshine licensing note:

- English models are MIT-licensed.
- Non-English Moonshine models, including Korean, are released under the Moonshine Community License.
