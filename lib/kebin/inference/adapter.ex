defmodule Kebin.Inference.Adapter do
  @moduledoc false

  @callback transcribe_chunk(map(), binary(), map()) :: String.t() | nil
  @callback translate_segment(String.t(), String.t()) :: String.t()
  @callback summarize(map(), [map()], String.t(), String.t()) :: %{
              title: String.t(),
              text: String.t()
            }
  @callback summarize_many(map(), [map()], [String.t()], String.t()) :: [
              %{
                language: String.t(),
                title: String.t(),
                text: String.t()
              }
            ]
  @callback synthesize(String.t(), map()) :: %{
              audio_url: String.t(),
              duration_ms: non_neg_integer()
            }
end
