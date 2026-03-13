defmodule Kebin.Inference.MockAdapter do
  @moduledoc false

  @behaviour Kebin.Inference.Adapter

  alias Kebin.Meetings.Store

  @samples [
    "Let us align on the release blockers before we commit to Friday.",
    "The mobile capture should stay lightweight and only stream audio chunks.",
    "We need Korean translation to remain segment-aligned with the English transcript.",
    "Summaries should be available on demand during the meeting and automatically at the end.",
    "Voice replay is useful after the meeting, but near-live dubbing is out of scope for v1.",
    "Keep the whole pipeline local so the team can run it on an internal server."
  ]

  @translations %{
    "Let us align on the release blockers before we commit to Friday." =>
      "금요일로 확정하기 전에 출시 차단 이슈를 먼저 정리합시다.",
    "The mobile capture should stay lightweight and only stream audio chunks." =>
      "모바일 캡처는 가볍게 유지하고 오디오 청크만 전송해야 합니다.",
    "We need Korean translation to remain segment-aligned with the English transcript." =>
      "한국어 번역은 영어 전사와 세그먼트 단위로 맞춰져 있어야 합니다.",
    "Summaries should be available on demand during the meeting and automatically at the end." =>
      "회의 중에는 요청 시 요약을 만들고 종료 시에는 자동으로 생성해야 합니다.",
    "Voice replay is useful after the meeting, but near-live dubbing is out of scope for v1." =>
      "음성 재생은 회의 후에 유용하지만 실시간에 가까운 더빙은 v1 범위를 벗어납니다.",
    "Keep the whole pipeline local so the team can run it on an internal server." =>
      "팀이 내부 서버에서 실행할 수 있도록 전체 파이프라인을 로컬로 유지해야 합니다."
  }

  @impl true
  def transcribe_chunk(meeting, payload, meta) do
    cond do
      byte_size(payload) < 32 ->
        nil

      text = Map.get(meta, "debug_text") || Map.get(meta, :debug_text) ->
        text

      true ->
        index = rem(Enum.count(meeting.transcript_segments), Enum.count(@samples))
        Enum.at(@samples, index)
    end
  end

  @impl true
  def translate_segment(text, "ko") do
    Map.get(@translations, text, "한국어 번역 초안: #{text}")
  end

  def translate_segment(text, "ja"), do: "日本語ドラフト: #{text}"
  def translate_segment(text, "zh"), do: "中文草稿: #{text}"

  def translate_segment(text, _language), do: text

  @impl true
  def summarize(_meeting, segments, language, mode) do
    lines =
      segments
      |> Enum.take(-4)
      |> Enum.map(&Map.fetch!(&1, :text))

    body =
      case language do
        "ko" ->
          [
            "핵심 논의:",
            Enum.map_join(lines, "\n", &"- #{translate_segment(&1, "ko")}"),
            summary_tail(mode, "ko")
          ]
          |> Enum.join("\n")

        _ ->
          [
            "Key points:",
            Enum.map_join(lines, "\n", &"- #{&1}"),
            summary_tail(mode, "en")
          ]
          |> Enum.join("\n")
      end

    %{
      title: summary_title(language, mode),
      text: body
    }
  end

  @impl true
  def summarize_many(meeting, segments, languages, mode) do
    Enum.map(languages, fn language ->
      summary = summarize(meeting, segments, language, mode)
      Map.put(summary, :language, language)
    end)
  end

  @impl true
  def synthesize(text, _voice_profile) do
    duration_ms = max(String.length(text) * 35, 1800)
    file_name = "tts-#{System.system_time(:millisecond)}.wav"
    audio_url = Store.write_generated_audio(file_name, silent_wav(duration_ms))
    %{audio_url: audio_url, duration_ms: duration_ms}
  end

  defp summary_title("ko", "auto-final"), do: "최종 한국어 요약"
  defp summary_title("ko", "full"), do: "전체 회의 한국어 요약"
  defp summary_title("ko", _mode), do: "선택 구간 한국어 요약"
  defp summary_title(_language, "auto-final"), do: "Final English Summary"
  defp summary_title(_language, "full"), do: "Full Meeting Summary"
  defp summary_title(_language, _mode), do: "Selected Range Summary"

  defp summary_tail("auto-final", "ko"), do: "결론: 회의 종료 시 자동 요약이 생성되었습니다."
  defp summary_tail("full", "ko"), do: "결론: 전체 전사를 기준으로 요약했습니다."
  defp summary_tail(_mode, "ko"), do: "결론: 선택한 세그먼트를 기준으로 요약했습니다."

  defp summary_tail("auto-final", _language),
    do: "Conclusion: generated automatically when the meeting ended."

  defp summary_tail("full", _language),
    do: "Conclusion: generated from the complete transcript."

  defp summary_tail(_mode, _language),
    do: "Conclusion: generated from the selected transcript range."

  defp silent_wav(duration_ms) do
    sample_rate = 8_000
    channels = 1
    bits_per_sample = 16
    sample_count = max(div(sample_rate * duration_ms, 1000), 1)
    byte_rate = sample_rate * channels * div(bits_per_sample, 8)
    block_align = channels * div(bits_per_sample, 8)
    data = :binary.copy(<<0, 0>>, sample_count)
    data_size = byte_size(data)

    <<
      "RIFF",
      36 + data_size::little-32,
      "WAVEfmt ",
      16::little-32,
      1::little-16,
      channels::little-16,
      sample_rate::little-32,
      byte_rate::little-32,
      block_align::little-16,
      bits_per_sample::little-16,
      "data",
      data_size::little-32,
      data::binary
    >>
  end
end
