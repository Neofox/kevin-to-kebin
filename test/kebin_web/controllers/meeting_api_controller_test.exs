defmodule KebinWeb.MeetingApiControllerTest do
  use KebinWeb.ConnCase, async: false

  test "creates and fetches meetings over the JSON API", %{conn: conn} do
    conn = post(conn, ~p"/api/meets", %{title: "Town hall"})

    %{"meeting" => %{"id" => id, "title" => "Town hall", "publisher_key" => publisher_key}} =
      json_response(conn, 200)

    assert is_binary(publisher_key)

    conn = get(build_conn(), ~p"/api/meets/#{id}")
    %{"meeting" => %{"id" => ^id}} = json_response(conn, 200)

    conn = get(build_conn(), ~p"/api/meets")
    %{"meetings" => meetings} = json_response(conn, 200)
    assert Enum.any?(meetings, &(&1["id"] == id))
  end
end
