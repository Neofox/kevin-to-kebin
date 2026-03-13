defmodule KebinWeb.MeetingLiveTest do
  use KebinWeb.ConnCase, async: false

  alias Kebin.Meetings

  test "meeting page mounts in publisher mode", %{conn: conn} do
    meeting = Meetings.create_meeting(%{title: "Publisher smoke test", asr_language: "ko"})

    {:ok, _view, html} =
      live(conn, ~p"/meets/#{meeting.id}?publisher_key=#{meeting.publisher_key}")

    assert html =~ "Publisher smoke test"
    assert html =~ "Start transcription"
    assert html =~ "Finish Meet"
    assert html =~ meeting.id
    assert html =~ "Speech recognition language"
    assert html =~ "ASR debug"
    assert html =~ "Capture window"
    assert html =~ "Live tuning"
    assert html =~ "Mic boost"
    assert html =~ "Noise gate"
    assert html =~ "Korean"
  end

  test "meeting page without publisher key falls back to viewer mode", %{conn: conn} do
    meeting = Meetings.create_meeting(%{title: "Viewer smoke test"})

    {:ok, _view, html} = live(conn, ~p"/meets/#{meeting.id}?role=publisher")

    assert html =~ "Viewer smoke test"
    assert html =~ "Viewer"
    refute html =~ "Finish Meet"
  end

  test "archived meeting shows replay form and settings link", %{conn: conn} do
    meeting = Meetings.create_meeting(%{title: "Archived replay"})
    Meetings.end_meeting(meeting.id)

    {:ok, _view, html} = live(conn, ~p"/meets/#{meeting.id}")

    assert html =~ "Replay the full meeting"
    assert html =~ "Settings"
    refute html =~ "Cloned playback profile"
  end

  test "publisher can update speech recognition language", %{conn: conn} do
    meeting = Meetings.create_meeting(%{title: "Language change"})

    {:ok, view, _html} =
      live(conn, ~p"/meets/#{meeting.id}?publisher_key=#{meeting.publisher_key}")

    assert has_element?(view, "#meeting-asr-form")

    view
    |> element("#meeting-asr-form")
    |> render_change(%{"meeting_asr" => %{"asr_language" => "ko"}})

    assert Meetings.get_meeting!(meeting.id).asr_language == "ko"
    assert has_element?(view, "#meeting-asr-form select option[selected][value='ko']")
  end
end
