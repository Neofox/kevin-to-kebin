defmodule Kebin.Inference do
  @moduledoc false

  def transcribe_chunk(meeting, payload, meta) do
    adapter().transcribe_chunk(meeting, payload, meta)
  end

  def translate_segment(text, language) do
    adapter().translate_segment(text, language)
  end

  def summarize(meeting, segments, language, mode) do
    adapter().summarize(meeting, segments, language, mode)
  end

  def summarize_many(meeting, segments, languages, mode) do
    adapter().summarize_many(meeting, segments, languages, mode)
  end

  def synthesize(text, voice_profile) do
    adapter().synthesize(text, voice_profile)
  end

  defp adapter do
    Application.get_env(:kebin, :inference_adapter, Kebin.Inference.MockAdapter)
  end
end
