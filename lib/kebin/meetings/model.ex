defmodule Kebin.Meetings.Model do
  @moduledoc false

  @asr_languages ~w(en ko)
  @summary_languages ~w(en ko)
  @default_settings %{
    preferred_translation_language: "ko"
  }

  def new_meeting(attrs \\ %{}) do
    now = now()
    title = Map.get(attrs, :title) || Map.get(attrs, "title") || default_title(now)

    %{
      id: new_id(),
      publisher_key: publisher_key(),
      title: title,
      asr_language:
        normalize_asr_language(Map.get(attrs, :asr_language) || Map.get(attrs, "asr_language")),
      status: "live",
      created_at: now,
      updated_at: now,
      started_at: now,
      ended_at: nil,
      transcript_segments: [],
      translation_segments: [],
      summaries: [],
      tts_artifacts: [],
      jobs: []
    }
  end

  def new_transcript_segment(meeting, text, started_at_ms, ended_at_ms) do
    %{
      id: new_id(),
      meeting_id: meeting.id,
      sequence: Enum.count(meeting.transcript_segments) + 1,
      text: text,
      started_at_ms: started_at_ms,
      ended_at_ms: ended_at_ms,
      created_at: now()
    }
  end

  def new_translation_segment(meeting_id, transcript_segment_id, text, language) do
    %{
      id: new_id(),
      meeting_id: meeting_id,
      transcript_segment_id: transcript_segment_id,
      language: language,
      text: text,
      created_at: now()
    }
  end

  def new_job(meeting_id, kind) do
    now = now()

    %{
      id: new_id(),
      meeting_id: meeting_id,
      kind: kind,
      status: "queued",
      created_at: now,
      updated_at: now,
      output_artifact_id: nil,
      error: nil
    }
  end

  def new_summary(meeting_id, language, mode, source_segment_ids, title, text) do
    %{
      id: new_id(),
      meeting_id: meeting_id,
      language: language,
      mode: mode,
      source_segment_ids: source_segment_ids,
      title: title,
      text: text,
      created_at: now()
    }
  end

  def new_tts_artifact(
        meeting_id,
        source_type,
        source_ids,
        voice_profile_id,
        text,
        audio_url,
        duration_ms
      ) do
    %{
      id: new_id(),
      meeting_id: meeting_id,
      source_type: source_type,
      source_ids: source_ids,
      voice_profile_id: voice_profile_id,
      text: text,
      audio_url: audio_url,
      duration_ms: duration_ms,
      created_at: now()
    }
  end

  def new_voice_profile(attrs) do
    %{
      id: new_id(),
      name: Map.fetch!(attrs, :name),
      reference_text: Map.get(attrs, :reference_text),
      original_file_name: Map.fetch!(attrs, :original_file_name),
      stored_file_name: Map.fetch!(attrs, :stored_file_name),
      created_at: now()
    }
  end

  def update_job(job, attrs) do
    Map.merge(job, Map.put(attrs, :updated_at, now()))
  end

  def meeting_list_item(meeting) do
    %{
      id: meeting.id,
      title: meeting.title,
      asr_language: meeting.asr_language,
      status: meeting.status,
      created_at: meeting.created_at,
      updated_at: meeting.updated_at,
      transcript_count: Enum.count(meeting.transcript_segments),
      summary_count: Enum.count(meeting.summaries)
    }
  end

  def normalize_meeting(nil), do: nil

  def normalize_meeting(raw) do
    %{
      id: raw["id"],
      publisher_key: raw["publisher_key"],
      title: raw["title"],
      asr_language: normalize_asr_language(raw["asr_language"]),
      status: raw["status"] || "live",
      created_at: raw["created_at"],
      updated_at: raw["updated_at"] || raw["created_at"],
      started_at: raw["started_at"] || raw["created_at"],
      ended_at: raw["ended_at"],
      transcript_segments: Enum.map(raw["transcript_segments"] || [], &normalize_map/1),
      translation_segments: Enum.map(raw["translation_segments"] || [], &normalize_map/1),
      summaries: Enum.map(raw["summaries"] || [], &normalize_map/1),
      tts_artifacts: Enum.map(raw["tts_artifacts"] || [], &normalize_map/1),
      jobs: Enum.map(raw["jobs"] || [], &normalize_map/1)
    }
  end

  def normalize_voice_profile(raw) do
    %{
      id: raw["id"],
      name: raw["name"],
      reference_text: raw["reference_text"] || raw["notes"],
      original_file_name: raw["original_file_name"],
      stored_file_name: raw["stored_file_name"],
      created_at: raw["created_at"]
    }
  end

  def normalize_settings(raw) do
    Map.merge(@default_settings, %{
      preferred_translation_language:
        raw["preferred_translation_language"] || @default_settings.preferred_translation_language
    })
  end

  def summary_languages, do: @summary_languages
  def asr_languages, do: @asr_languages
  def default_settings, do: @default_settings

  def normalize_asr_language(language) when language in @asr_languages, do: language
  def normalize_asr_language(_language), do: "en"

  defp normalize_map(map) do
    map
    |> Enum.map(fn {key, value} -> {String.to_existing_atom(key), value} end)
    |> Map.new()
  end

  defp now do
    DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  end

  defp default_title(now) do
    "Meeting #{String.slice(now, 0, 16)}"
  end

  defp new_id do
    :crypto.strong_rand_bytes(5)
    |> Base.encode16(case: :lower)
  end

  defp publisher_key do
    :crypto.strong_rand_bytes(18)
    |> Base.url_encode64(padding: false)
  end
end
