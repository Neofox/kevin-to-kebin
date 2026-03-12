defmodule KebinWeb.SettingsLiveTest do
  use KebinWeb.ConnCase, async: false

  test "settings page mounts", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/settings")

    assert html =~ "Preferred target language"
    assert html =~ "Shared cloned playback references"
    assert html =~ "Reference text"
  end
end
