# Kebin

To start your Phoenix server:

* Run `mix setup` to install and setup dependencies
* Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

Now you can visit [`localhost:4000`](http://localhost:4000) from your browser.

## Local env file

`config/runtime.exs` now loads `.env`, `.env.local`, `.env.<env>`, and `.env.<env>.local` before reading runtime configuration. Existing shell environment variables still win.

Copy [`/Users/3i-a1-2025-005/Developer/perso/kevin-to-kebin/.env.example`](/Users/3i-a1-2025-005/Developer/perso/kevin-to-kebin/.env.example) to `.env` and adjust the values for your local setup.

## Model backends

The app ships with a mock inference adapter by default. A real `Req`-based service adapter is available and can be enabled with:

```bash
export KEBIN_INFERENCE_ADAPTER=service
```

Integration details for LM Studio plus the ASR/TTS Python services are documented in [`docs/model_integration.md`](docs/model_integration.md).

Ready to run in production? Please [check our deployment guides](https://hexdocs.pm/phoenix/deployment.html).

## Learn more

* Official website: https://www.phoenixframework.org/
* Guides: https://hexdocs.pm/phoenix/overview.html
* Docs: https://hexdocs.pm/phoenix
* Forum: https://elixirforum.com/c/phoenix-forum
* Source: https://github.com/phoenixframework/phoenix
