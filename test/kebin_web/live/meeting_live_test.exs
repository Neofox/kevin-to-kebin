defmodule KebinWeb.MeetingLiveTest do
  use KebinWeb.ConnCase, async: false

  alias Kebin.Meetings

  test "meeting page mounts in publisher mode", %{conn: conn} do
    meeting = Meetings.create_meeting(%{title: "Publisher smoke test", asr_language: "ko"})

    {:ok, view, _html} =
      live(conn, ~p"/meets/#{meeting.id}?publisher_key=#{meeting.publisher_key}")

    assert has_element?(view, "#meeting-id-card")
    assert has_element?(view, "#toggle-capture-button")
    assert has_element?(view, "#finish-meeting-button")
    assert has_element?(view, "#meeting-asr-form")
    assert has_element?(view, "#publisher-boost")
    assert has_element?(view, "#publisher-gate")
    assert render(view) =~ "Publisher smoke test"
    assert render(view) =~ meeting.id
    assert render(view) =~ "Korean"
  end

  test "meeting page without publisher key falls back to viewer mode", %{conn: conn} do
    meeting = Meetings.create_meeting(%{title: "Viewer smoke test"})

    {:ok, view, html} = live(conn, ~p"/meets/#{meeting.id}?role=publisher")

    assert html =~ "Viewer smoke test"
    assert html =~ "Viewer"
    refute has_element?(view, "#finish-meeting-button")
  end

  test "archived meeting shows replay form and settings link", %{conn: conn} do
    meeting = Meetings.create_meeting(%{title: "Archived replay"})
    Meetings.end_meeting(meeting.id)

    {:ok, view, html} = live(conn, ~p"/meets/#{meeting.id}")

    assert has_element?(view, "#meeting-replay-form")
    assert has_element?(view, "#delete-meeting-button")
    assert html =~ "Settings"
    refute html =~ "Cloned playback profile"
  end

  test "archived meeting can be deleted from the live view", %{conn: conn} do
    meeting = Meetings.create_meeting(%{title: "Archived delete"})
    Meetings.end_meeting(meeting.id)

    {:ok, view, _html} = live(conn, ~p"/meets/#{meeting.id}")

    view
    |> element("#delete-meeting-button")
    |> render_click()

    assert_redirect(view, ~p"/")

    assert_raise ArgumentError, fn ->
      Meetings.get_meeting!(meeting.id)
    end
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
