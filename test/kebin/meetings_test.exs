defmodule Kebin.MeetingsTest do
  use ExUnit.Case, async: false

  alias Kebin.Meetings
  alias Kebin.Meetings.Store

  test "publisher-controlled lifecycle archives before summary and replay" do
    meeting = Meetings.create_meeting(%{title: "Architecture review", asr_language: "ko"})

    assert meeting.status == "live"
    assert meeting.asr_language == "ko"
    assert is_binary(meeting.publisher_key)
    assert Enum.any?(Meetings.list_meetings(), &(&1.id == meeting.id))

    assert {:error, :not_publisher} =
             Meetings.claim_publisher(meeting.id, "client-a", "wrong-key")

    assert {:ok, _runtime} =
             Meetings.claim_publisher(meeting.id, "client-a", meeting.publisher_key)

    assert {:ok, _segment} =
             Meetings.ingest_audio_chunk(
               meeting.id,
               <<1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22,
                 23, 24, 25, 26, 27, 28, 29, 30, 31, 32>>,
               %{"duration_ms" => 1500}
             )

    assert {:error, :meeting_still_live} =
             Meetings.request_summary(meeting.id, [], ["en", "ko"], "full")

    assert {:ok, meeting} = Meetings.update_meeting_asr_language(meeting.id, "en")
    assert meeting.asr_language == "en"

    profile =
      Meetings.create_voice_profile(%{
        name: "Leader",
        reference_text: "Hello team, this is the reference sample.",
        original_file_name: "leader.wav",
        stored_file_name: "leader.wav"
      })

    assert {:ok, ended} = Meetings.end_meeting(meeting.id)
    assert ended.status == "ended"
    assert ended.summaries == []

    assert {:ok, summaries} = Meetings.request_summary(meeting.id, [], ["en", "ko"], "full")
    assert Enum.count(summaries) == 2

    assert {:ok, refreshed_summaries} =
             Meetings.request_summary(meeting.id, [], ["en", "ko"], "full")

    assert Enum.count(refreshed_summaries) == 2

    refreshed_meeting = Meetings.get_meeting!(meeting.id)
    assert Enum.count(refreshed_meeting.summaries) == 2
    assert Enum.sort(Enum.map(refreshed_meeting.summaries, & &1.language)) == ["en", "ko"]

    assert {:ok, artifact} = Meetings.request_tts(meeting.id, profile.id, "meeting-en", [])
    assert artifact.audio_url =~ "/generated_audio/"
  end

  test "meeting auto-archives after the last tracked viewer disconnects" do
    previous_timeout = Application.get_env(:kebin, :meeting_idle_timeout_ms)
    Application.put_env(:kebin, :meeting_idle_timeout_ms, 10)

    on_exit(fn ->
      if is_nil(previous_timeout) do
        Application.delete_env(:kebin, :meeting_idle_timeout_ms)
      else
        Application.put_env(:kebin, :meeting_idle_timeout_ms, previous_timeout)
      end
    end)

    meeting = Meetings.create_meeting(%{title: "Idle archive"})
    meeting_id = meeting.id
    Meetings.subscribe(meeting.id)

    viewer_pid =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    viewer_ref = Process.monitor(viewer_pid)

    assert :ok = Meetings.track_viewer(meeting.id, "viewer-1", viewer_pid)

    Process.exit(viewer_pid, :shutdown)

    assert_receive {:DOWN, ^viewer_ref, :process, ^viewer_pid, :shutdown}
    assert_receive {:meeting_updated, %{id: ^meeting_id, status: "ended"}}, 1_000
    assert Meetings.get_meeting!(meeting_id).status == "ended"
  end

  test "request_summary retries missing languages from a partial batch response" do
    previous_adapter = Application.get_env(:kebin, :inference_adapter)
    Application.put_env(:kebin, :inference_adapter, Kebin.Inference.MissingLanguageAdapter)

    on_exit(fn ->
      if previous_adapter do
        Application.put_env(:kebin, :inference_adapter, previous_adapter)
      else
        Application.delete_env(:kebin, :inference_adapter)
      end
    end)

    meeting = Meetings.create_meeting(%{title: "Fallback summary"})

    assert {:ok, _segment} =
             Meetings.ingest_audio_chunk(
               meeting.id,
               <<1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22,
                 23, 24, 25, 26, 27, 28, 29, 30, 31, 32>>,
               %{"duration_ms" => 1500}
             )

    assert {:ok, _ended} = Meetings.end_meeting(meeting.id)

    assert {:ok, summaries} = Meetings.request_summary(meeting.id, [], ["en", "ko"], "full")
    assert Enum.sort(Enum.map(summaries, & &1.language)) == ["en", "ko"]
    assert Enum.all?(summaries, &(String.trim(&1.text) != ""))
  end

  test "delete_meeting removes archived meetings and generated audio" do
    meeting = Meetings.create_meeting(%{title: "Delete me"})
    {:ok, ended} = Meetings.end_meeting(meeting.id)

    audio_file = "delete-#{meeting.id}.wav"
    audio_url = Store.write_generated_audio(audio_file, "audio")

    ended_with_artifact =
      ended
      |> Map.put(:tts_artifacts, [
        %{audio_url: audio_url, duration_ms: 1000, source_type: "meeting-en"}
      ])
      |> Store.save_meeting()

    assert File.exists?(
             Path.join(
               Application.fetch_env!(:kebin, :generated_audio_dir),
               Path.basename(audio_url)
             )
           )

    assert :ok = Meetings.delete_meeting(ended_with_artifact.id)

    refute File.exists?(
             Path.join(
               Application.fetch_env!(:kebin, :generated_audio_dir),
               Path.basename(audio_url)
             )
           )

    assert_raise ArgumentError, fn ->
      Meetings.get_meeting!(ended_with_artifact.id)
    end
  end

  test "cleanup calls ignore deleted meetings" do
    meeting = Meetings.create_meeting(%{title: "Delete cleanup"})
    {:ok, _ended} = Meetings.end_meeting(meeting.id)

    assert :ok = Meetings.delete_meeting(meeting.id)
    assert :ok = Meetings.untrack_viewer(meeting.id, "viewer-1")

    assert {:error, :not_found} =
             Meetings.end_meeting_if_publisher(meeting.id, meeting.publisher_key)
  end
end
