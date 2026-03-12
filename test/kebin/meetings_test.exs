defmodule Kebin.MeetingsTest do
  use ExUnit.Case, async: false

  alias Kebin.Meetings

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

    assert {:ok, artifact} = Meetings.request_tts(meeting.id, profile.id, "meeting-en", [])
    assert artifact.audio_url =~ "/generated_audio/"
  end
end
