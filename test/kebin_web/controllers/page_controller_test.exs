defmodule KebinWeb.PageControllerTest do
  use KebinWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    html = html_response(conn, 200)
    assert html =~ "One publisher, many viewers, zero auth screens."
    assert html =~ "Previous meets"
  end
end
