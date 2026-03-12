defmodule KebinWeb.VoiceProfileApiController do
  use KebinWeb, :controller

  alias Kebin.Meetings
  alias Kebin.Meetings.Store

  def index(conn, _params) do
    json(conn, %{voice_profiles: Meetings.list_voice_profiles()})
  end

  def create(conn, %{"name" => name, "sample" => %Plug.Upload{} = upload} = params) do
    stored_file_name = Store.persist_upload(upload.path, upload.filename)

    profile =
      Meetings.create_voice_profile(%{
        name: name,
        reference_text: params["reference_text"],
        original_file_name: upload.filename,
        stored_file_name: stored_file_name
      })

    json(conn, %{voice_profile: profile})
  end
end
