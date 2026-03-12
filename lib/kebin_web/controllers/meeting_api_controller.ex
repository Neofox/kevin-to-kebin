defmodule KebinWeb.MeetingApiController do
  use KebinWeb, :controller

  alias Kebin.Meetings

  def index(conn, _params) do
    json(conn, %{meetings: Meetings.list_meetings()})
  end

  def create(conn, params) do
    meeting =
      Meetings.create_meeting(%{
        title: params["title"],
        asr_language: params["asr_language"]
      })

    json(conn, %{meeting: meeting})
  end

  def show(conn, %{"id" => id}) do
    json(conn, %{meeting: Meetings.get_meeting!(id)})
  end

  def summaries(conn, %{"id" => id} = params) do
    settings = Meetings.get_settings()
    languages = params["languages"] || Enum.uniq(["en", settings.preferred_translation_language])
    {:ok, summaries} = Meetings.request_summary(id, [], languages, "full")
    json(conn, %{summaries: summaries})
  end

  def tts(conn, %{"id" => id, "voice_profile_id" => voice_profile_id} = params) do
    language = params["language"] || "en"
    source_type = params["source_type"] || "meeting-#{language}"
    source_ids = params["source_ids"] || []
    {:ok, artifact} = Meetings.request_tts(id, voice_profile_id, source_type, source_ids)
    json(conn, %{artifact: artifact})
  end

  def end_meeting(conn, %{"id" => id}) do
    {:ok, meeting} = Meetings.end_meeting(id)
    json(conn, %{meeting: meeting})
  end
end
