defmodule Kebin.Meetings.MeetingServer do
  @moduledoc false

  use GenServer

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
      case Inference.transcribe_chunk(state.meeting, payload, meta) do
        nil ->
          {:reply, :ignored, state}

        text ->
          {segment, translation, meeting} = append_segment(state.meeting, text, meta)
          new_state = %{state | meeting: meeting}
          Meetings.broadcast_segment(meeting.id, segment, translation)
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

  defp append_segment(meeting, text, meta) do
    target_language = Meetings.get_settings().preferred_translation_language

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
    translation_text = Inference.translate_segment(text, target_language)

    translation =
      Model.new_translation_segment(meeting.id, segment.id, translation_text, target_language)

    updated =
      meeting
      |> Map.update!(:transcript_segments, &(&1 ++ [segment]))
      |> Map.update!(:translation_segments, &(&1 ++ [translation]))
      |> Map.put(:updated_at, now())
      |> Store.save_meeting()

    {segment, translation, updated}
  end

  defp build_summaries(meeting, segment_ids, languages, mode) do
    source_segments = selected_segments(meeting, segment_ids)

    {jobs, summaries} =
      Enum.map(languages, fn language ->
        job =
          meeting.id
          |> Model.new_job("summary")
          |> Model.update_job(%{status: "running"})

        result = Inference.summarize(meeting, source_segments, language, mode)

        summary =
          Model.new_summary(
            meeting.id,
            language,
            mode,
            Enum.map(source_segments, & &1.id),
            result.title,
            result.text
          )

        completed_job =
          job
          |> Model.update_job(%{
            status: "completed",
            output_artifact_id: summary.id
          })

        {completed_job, summary}
      end)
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
    synthesis = Inference.synthesize(text, voice_profile)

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
    source_ids
    |> selected_segments_from_ids(meeting)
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

  defp selected_segments_from_ids(ids, meeting) do
    id_set = MapSet.new(ids)
    Enum.filter(meeting.transcript_segments, &MapSet.member?(id_set, &1.id))
  end

  defp now do
    DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  end
end
