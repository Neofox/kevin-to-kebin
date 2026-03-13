defmodule Kebin.Meetings.MeetingServer do
  @moduledoc false

  use GenServer
  require Logger

  alias Kebin.Inference
  alias Kebin.Meetings
  alias Kebin.Meetings.Model
  alias Kebin.Meetings.Store

  def start_link(meeting_id) do
    GenServer.start_link(__MODULE__, meeting_id, name: Meetings.via(meeting_id))
  end

  @impl true
  def init(meeting_id) do
    meeting = Store.load_meeting(meeting_id) || raise "unknown meeting #{meeting_id}"
    {:ok, %{meeting: meeting, publisher_client_id: nil}}
  end

  @impl true
  def handle_call(:snapshot, _from, state) do
    {:reply,
     %{meeting: state.meeting, publisher_connected: not is_nil(state.publisher_client_id)}, state}
  end

  def handle_call({:claim_publisher, client_id, publisher_key}, _from, state) do
    cond do
      not Meetings.publisher?(state.meeting, publisher_key) ->
        {:reply, {:error, :not_publisher}, state}

      state.publisher_client_id in [nil, client_id] ->
        new_state = %{state | publisher_client_id: client_id}
        Meetings.broadcast_runtime(state.meeting.id, %{publisher_connected: true})
        {:reply, {:ok, %{publisher_connected: true}}, new_state}

      true ->
        {:reply, {:error, :publisher_taken}, state}
    end
  end

  def handle_call({:release_publisher, client_id}, _from, state) do
    if state.publisher_client_id == client_id do
      Meetings.broadcast_runtime(state.meeting.id, %{publisher_connected: false})
      {:reply, :ok, %{state | publisher_client_id: nil}}
    else
      {:reply, :ok, state}
    end
  end

  def handle_call({:ingest_audio, payload, meta}, _from, state) do
    if state.meeting.status == "ended" do
      {:reply, {:error, :meeting_ended}, state}
    else
      Logger.info(
        "ASR chunk received meeting_id=#{state.meeting.id} bytes=#{byte_size(payload)} duration_ms=#{meta_value(meta, "duration_ms")} sample_rate=#{meta_value(meta, "sample_rate")} chunk_index=#{meta_value(meta, "chunk_index")} rms=#{meta_value(meta, "rms_level")} peak=#{meta_value(meta, "peak_level")}"
      )

      case Inference.transcribe_chunk(state.meeting, payload, meta) do
        nil ->
          Logger.info(
            "ASR chunk ignored meeting_id=#{state.meeting.id} chunk_index=#{meta_value(meta, "chunk_index")}"
          )

          {:reply, :ignored, state}

        text ->
          Logger.info(
            "ASR transcript accepted meeting_id=#{state.meeting.id} chunk_index=#{meta_value(meta, "chunk_index")} text_len=#{String.length(text)} preview=#{inspect(truncate_text(text))}"
          )

          {segment, meeting} = append_transcript_segment(state.meeting, text, meta)
          new_state = %{state | meeting: meeting}
          maybe_translate_segment_async(self(), meeting, segment)
          Meetings.broadcast_segment(meeting.id, segment, nil)
          {:reply, {:ok, segment}, new_state}
      end
    end
  end

  def handle_call({:request_summary, segment_ids, languages, mode}, _from, state) do
    if state.meeting.status != "ended" do
      {:reply, {:error, :meeting_still_live}, state}
    else
      {meeting, jobs, summaries} = build_summaries(state.meeting, segment_ids, languages, mode)
      new_state = %{state | meeting: meeting}

      Enum.zip(jobs, summaries)
      |> Enum.each(fn {job, summary} -> Meetings.broadcast_summary(meeting.id, summary, job) end)

      {:reply, {:ok, summaries}, new_state}
    end
  end

  def handle_call({:request_tts, voice_profile, source_type, source_ids}, _from, state) do
    if state.meeting.status != "ended" do
      {:reply, {:error, :meeting_still_live}, state}
    else
      {meeting, job, artifact} = build_tts(state.meeting, voice_profile, source_type, source_ids)
      new_state = %{state | meeting: meeting}
      Meetings.broadcast_tts(meeting.id, artifact, job)
      {:reply, {:ok, artifact}, new_state}
    end
  end

  def handle_call({:update_asr_language, asr_language}, _from, state) do
    updated_meeting =
      state.meeting
      |> Map.put(:asr_language, asr_language)
      |> Map.put(:updated_at, now())
      |> Store.save_meeting()

    Meetings.broadcast_meeting(updated_meeting)
    {:reply, {:ok, updated_meeting}, %{state | meeting: updated_meeting}}
  end

  def handle_call(:end_meeting, _from, state) do
    if state.meeting.status == "ended" do
      {:reply, {:ok, state.meeting}, state}
    else
      ended_meeting =
        state.meeting
        |> Map.merge(%{
          status: "ended",
          ended_at: now(),
          updated_at: now()
        })
        |> Store.save_meeting()

      Meetings.broadcast_meeting(ended_meeting)
      new_state = %{meeting: ended_meeting, publisher_client_id: nil}

      Meetings.broadcast_runtime(ended_meeting.id, %{publisher_connected: false})
      {:reply, {:ok, ended_meeting}, new_state}
    end
  end

  @impl true
  def handle_info(
        {:translation_ready, meeting_id, segment, target_language, translation_text},
        state
      ) do
    if state.meeting.id == meeting_id do
      if Enum.any?(state.meeting.translation_segments, &(&1.transcript_segment_id == segment.id)) do
        {:noreply, state}
      else
        translation =
          Model.new_translation_segment(meeting_id, segment.id, translation_text, target_language)

        updated_meeting =
          state.meeting
          |> Map.update!(:translation_segments, &(&1 ++ [translation]))
          |> Map.put(:updated_at, now())
          |> Store.save_meeting()

        Meetings.broadcast_segment(meeting_id, segment, translation)
        {:noreply, %{state | meeting: updated_meeting}}
      end
    else
      {:noreply, state}
    end
  end

  defp append_transcript_segment(meeting, text, meta) do
    duration_ms =
      meta["duration_ms"] ||
        meta[:duration_ms] ||
        1500

    started_at_ms =
      case List.last(meeting.transcript_segments) do
        nil -> 0
        last -> last.ended_at_ms
      end

    ended_at_ms = started_at_ms + duration_ms

    segment = Model.new_transcript_segment(meeting, text, started_at_ms, ended_at_ms)

    updated =
      meeting
      |> Map.update!(:transcript_segments, &(&1 ++ [segment]))
      |> Map.put(:updated_at, now())
      |> Store.save_meeting()

    {segment, updated}
  end

  defp build_summaries(meeting, segment_ids, languages, mode) do
    source_segments = selected_segments(meeting, segment_ids)

    {jobs, summaries} =
      Enum.map(languages, &build_summary(meeting, source_segments, &1, mode))
      |> Enum.unzip()

    updated =
      meeting
      |> Map.update!(:jobs, &(&1 ++ jobs))
      |> Map.update!(:summaries, &(&1 ++ summaries))
      |> Map.put(:updated_at, now())
      |> Store.save_meeting()

    {updated, jobs, summaries}
  end

  defp build_tts(meeting, voice_profile, source_type, source_ids) do
    job =
      meeting.id
      |> Model.new_job("tts")
      |> Model.update_job(%{status: "running"})

    text = tts_text(meeting, source_type, source_ids)
    synthesis = safe_synthesize(text, voice_profile)

    artifact =
      Model.new_tts_artifact(
        meeting.id,
        source_type,
        source_ids,
        voice_profile.id,
        text,
        synthesis.audio_url,
        synthesis.duration_ms
      )

    completed_job =
      job
      |> Model.update_job(%{
        status: "completed",
        output_artifact_id: artifact.id
      })

    updated =
      meeting
      |> Map.update!(:jobs, &(&1 ++ [completed_job]))
      |> Map.update!(:tts_artifacts, &(&1 ++ [artifact]))
      |> Map.put(:updated_at, now())
      |> Store.save_meeting()

    {updated, completed_job, artifact}
  end

  defp selected_segments(meeting, []), do: meeting.transcript_segments
  defp selected_segments(meeting, nil), do: meeting.transcript_segments

  defp selected_segments(meeting, ids) do
    id_set = MapSet.new(ids)
    Enum.filter(meeting.transcript_segments, &MapSet.member?(id_set, &1.id))
  end

  defp tts_text(meeting, "summary", [summary_id | _rest]) do
    case Enum.find(meeting.summaries, &(&1.id == summary_id)) do
      nil -> "No summary available."
      summary -> summary.text
    end
  end

  defp tts_text(meeting, "transcript-selection", source_ids) do
    meeting
    |> selected_segments(source_ids)
    |> Enum.map_join(" ", & &1.text)
  end

  defp tts_text(meeting, "meeting-en", _source_ids) do
    meeting.transcript_segments
    |> Enum.map_join(" ", & &1.text)
  end

  defp tts_text(meeting, "meeting-ko", _source_ids) do
    meeting.translation_segments
    |> Enum.filter(&(&1.language == "ko"))
    |> Enum.sort_by(& &1.created_at)
    |> Enum.map_join(" ", & &1.text)
  end

  defp now do
    DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  end

  defp safe_translate_segment(text, language) do
    Inference.translate_segment(text, language)
  rescue
    error ->
      log_inference_failure("translation", Exception.message(error))
      text
  catch
    kind, reason ->
      log_inference_failure("translation", inspect({kind, reason}))
      text
  end

  defp maybe_translate_segment_async(server_pid, meeting, segment) do
    target_language = Meetings.get_settings().preferred_translation_language

    if target_language == "en" do
      send(server_pid, {:translation_ready, meeting.id, segment, "en", segment.text})
    else
      Task.start(fn ->
        translation_text = safe_translate_segment(segment.text, target_language)

        send(
          server_pid,
          {:translation_ready, meeting.id, segment, target_language, translation_text}
        )
      end)
    end
  end

  defp safe_summarize(meeting, source_segments, language, mode) do
    {:ok, Inference.summarize(meeting, source_segments, language, mode)}
  rescue
    error ->
      log_inference_failure("summary", Exception.message(error))
      {:error, error}
  catch
    kind, reason ->
      log_inference_failure("summary", inspect({kind, reason}))
      {:error, reason}
  end

  defp safe_synthesize(text, voice_profile) do
    Inference.synthesize(text, voice_profile)
  rescue
    error ->
      log_inference_failure("tts", Exception.message(error))
      raise error
  catch
    kind, reason ->
      log_inference_failure("tts", inspect({kind, reason}))
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp build_summary(meeting, source_segments, language, mode) do
    job =
      meeting.id
      |> Model.new_job("summary")
      |> Model.update_job(%{status: "running"})

    source_segment_ids = Enum.map(source_segments, & &1.id)

    {title, text, job_updates} =
      case safe_summarize(meeting, source_segments, language, mode) do
        {:ok, result} ->
          {result.title, result.text, %{status: "completed"}}

        {:error, reason} ->
          {fallback_summary_title(language, mode),
           fallback_summary_text(source_segments, language),
           %{status: "failed", error: inspect(reason)}}
      end

    summary =
      Model.new_summary(meeting.id, language, mode, source_segment_ids, title, text)

    completed_job =
      job
      |> Model.update_job(Map.put(job_updates, :output_artifact_id, summary.id))

    {completed_job, summary}
  end

  defp log_inference_failure(kind, reason) do
    Logger.error("#{kind} failed: #{reason}")
  end

  defp meta_value(meta, key) when is_map(meta) do
    case key do
      "chunk_index" -> Map.get(meta, "chunk_index") || Map.get(meta, :chunk_index)
      "duration_ms" -> Map.get(meta, "duration_ms") || Map.get(meta, :duration_ms)
      "peak_level" -> Map.get(meta, "peak_level") || Map.get(meta, :peak_level)
      "rms_level" -> Map.get(meta, "rms_level") || Map.get(meta, :rms_level)
      "sample_rate" -> Map.get(meta, "sample_rate") || Map.get(meta, :sample_rate)
      _other -> nil
    end
  end

  defp truncate_text(text, max_length \\ 80)

  defp truncate_text(text, max_length) when is_binary(text) and byte_size(text) > max_length do
    String.slice(text, 0, max_length) <> "..."
  end

  defp truncate_text(text, _max_length), do: text

  defp fallback_summary_title("ko", _mode), do: "한국어 요약"
  defp fallback_summary_title(_language, _mode), do: "Meeting Summary"

  defp fallback_summary_text([], "ko"), do: "요약할 전사가 없습니다."
  defp fallback_summary_text([], _language), do: "No transcript available to summarize."

  defp fallback_summary_text(source_segments, _language) do
    source_segments
    |> Enum.take(-5)
    |> Enum.map_join("\n", &"- #{&1.text}")
  end
end
