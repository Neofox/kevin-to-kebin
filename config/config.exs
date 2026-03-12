# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :kebin,
  generators: [timestamp_type: :utc_datetime],
  inference_adapter: Kebin.Inference.MockAdapter,
  inference_services: [
    llm: [
      base_url: "http://127.0.0.1:1234/v1",
      path: "/chat/completions",
      model: "qwen3.5-4b-mlx",
      api_key: nil,
      connect_timeout: 15_000,
      receive_timeout: 120_000
    ],
    asr: [
      base_url: "http://127.0.0.1:8091",
      path: "/v1/transcriptions",
      api_key: nil,
      language: nil,
      min_bytes: 32,
      connect_timeout: 15_000,
      receive_timeout: 120_000
    ],
    tts: [
      base_url: "http://127.0.0.1:8092",
      path: "/v1/voice-clone",
      api_key: nil,
      connect_timeout: 15_000,
      receive_timeout: 120_000
    ]
  ],
  storage_root: Path.expand("../data", __DIR__),
  voice_upload_dir: Path.expand("../priv/static/uploads/voices", __DIR__),
  generated_audio_dir: Path.expand("../priv/static/generated_audio", __DIR__)

# Configure the endpoint
config :kebin, KebinWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: KebinWeb.ErrorHTML, json: KebinWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Kebin.PubSub,
  live_view: [signing_salt: "Lpryf3ec"]

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  kebin: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  kebin: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

config :mime, :types, %{
  "audio/mp4" => ["m4a"]
}

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
