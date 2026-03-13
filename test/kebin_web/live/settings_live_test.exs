defmodule KebinWeb.SettingsLiveTest do
  use KebinWeb.ConnCase, async: false

  test "settings page mounts", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings")

    assert has_element?(view, "#settings-form")
    assert has_element?(view, "#voice-profile-form")
    assert has_element?(view, "#voice_profile_reference_text")
  end
end
