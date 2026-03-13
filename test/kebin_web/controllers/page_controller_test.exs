defmodule KebinWeb.PageControllerTest do
  use KebinWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    html = html_response(conn, 200)
    assert html =~ "create-meeting-form"
    assert html =~ "join-meeting-form"
    assert html =~ "Open an existing room"
  end
end
