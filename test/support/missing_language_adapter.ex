defmodule Kebin.Inference.MissingLanguageAdapter do
  @moduledoc false

  @behaviour Kebin.Inference.Adapter

  alias Kebin.Inference.MockAdapter

  @impl true
  def transcribe_chunk(meeting, payload, meta),
    do: MockAdapter.transcribe_chunk(meeting, payload, meta)

  @impl true
  def translate_segment(text, language), do: MockAdapter.translate_segment(text, language)

  @impl true
  def summarize(meeting, segments, language, mode),
    do: MockAdapter.summarize(meeting, segments, language, mode)

  @impl true
  def summarize_many(meeting, segments, _languages, mode) do
    [
      meeting
      |> MockAdapter.summarize(segments, "en", mode)
      |> Map.put(:language, "en")
    ]
  end

  @impl true
  def synthesize(text, voice_profile), do: MockAdapter.synthesize(text, voice_profile)
end
