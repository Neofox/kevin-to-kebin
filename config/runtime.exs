import Config

dotenv_value = fn raw ->
  trimmed = String.trim(raw)

  cond do
    String.length(trimmed) >= 2 and String.starts_with?(trimmed, "\"") and
        String.ends_with?(trimmed, "\"") ->
      trimmed
      |> String.trim_leading("\"")
      |> String.trim_trailing("\"")
      |> String.replace("\\n", "\n")
      |> String.replace("\\\"", "\"")

    String.length(trimmed) >= 2 and String.starts_with?(trimmed, "'") and
        String.ends_with?(trimmed, "'") ->
      trimmed
      |> String.trim_leading("'")
      |> String.trim_trailing("'")

    true ->
      trimmed
  end
end

load_dotenv = fn path ->
  if File.exists?(path) do
    path
    |> File.stream!([], :line)
    |> Enum.each(fn line ->
      trimmed = String.trim(line)

      cond do
        trimmed == "" or String.starts_with?(trimmed, "#") ->
          :ok

        true ->
          normalized = String.replace_prefix(trimmed, "export ", "")

          case String.split(normalized, "=", parts: 2) do
            [key, value] ->
              env_key = String.trim(key)

              if env_key != "" and is_nil(System.get_env(env_key)) do
                System.put_env(env_key, dotenv_value.(value))
              end

            _other ->
              :ok
          end
      end
    end)
  end
end

if config_env() != :test do
  for file_name <- [
        ".env",
        ".env.local",
        ".env.#{config_env()}",
        ".env.#{config_env()}.local"
      ] do
    file_name
    |> Path.expand(Path.expand("..", __DIR__))
    |> load_dotenv.()
  end
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/kebin start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :kebin, KebinWeb.Endpoint, server: true
end

config :kebin, KebinWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() != :test and System.get_env("KEBIN_INFERENCE_ADAPTER") == "service" do
  config :kebin, :inference_adapter, Kebin.Inference.ServiceAdapter
end

config :kebin, :inference_services,
  llm: [
    base_url: System.get_env("KEBIN_LLM_BASE_URL", "http://127.0.0.1:1234/v1"),
    path: System.get_env("KEBIN_LLM_PATH", "/chat/completions"),
    model: System.get_env("KEBIN_LLM_MODEL", "qwen3.5-4b-mlx"),
    api_key: System.get_env("KEBIN_LLM_API_KEY"),
    connect_timeout: String.to_integer(System.get_env("KEBIN_LLM_CONNECT_TIMEOUT", "15000")),
    receive_timeout: String.to_integer(System.get_env("KEBIN_LLM_RECEIVE_TIMEOUT", "120000"))
  ],
  asr: [
    base_url: System.get_env("KEBIN_ASR_BASE_URL", "http://127.0.0.1:8091"),
    path: System.get_env("KEBIN_ASR_PATH", "/v1/transcriptions"),
    api_key: System.get_env("KEBIN_ASR_API_KEY"),
    language: System.get_env("KEBIN_ASR_LANGUAGE"),
    min_bytes: String.to_integer(System.get_env("KEBIN_ASR_MIN_BYTES", "32")),
    connect_timeout: String.to_integer(System.get_env("KEBIN_ASR_CONNECT_TIMEOUT", "15000")),
    receive_timeout: String.to_integer(System.get_env("KEBIN_ASR_RECEIVE_TIMEOUT", "120000"))
  ],
  tts: [
    base_url: System.get_env("KEBIN_TTS_BASE_URL", "http://127.0.0.1:8092"),
    path: System.get_env("KEBIN_TTS_PATH", "/v1/voice-clone"),
    api_key: System.get_env("KEBIN_TTS_API_KEY"),
    connect_timeout: String.to_integer(System.get_env("KEBIN_TTS_CONNECT_TIMEOUT", "15000")),
    receive_timeout: String.to_integer(System.get_env("KEBIN_TTS_RECEIVE_TIMEOUT", "120000"))
  ]

if config_env() == :prod do
  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :kebin, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :kebin, KebinWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :kebin, KebinWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :kebin, KebinWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
