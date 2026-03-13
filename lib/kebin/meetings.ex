defmodule Kebin.Meetings do
  @moduledoc false

  alias Kebin.Meetings.MeetingServer
  alias Kebin.Meetings.Model
  alias Kebin.Meetings.Store

  @history_topic "meetings:history"

  def list_meetings do
    Store.list_meetings() |> Enum.map(&Model.meeting_list_item/1)
  end

  def create_meeting(attrs \\ %{}) do
    meeting =
      attrs
      |> Model.new_meeting()
      |> Store.save_meeting()

    broadcast_history()
    meeting
  end

  def get_meeting!(meeting_id) do
    case Store.load_meeting(meeting_id) do
      nil -> raise ArgumentError, "meeting #{meeting_id} not found"
      meeting -> meeting
    end
  end

  def meeting_snapshot(meeting_id) do
    pid = ensure_started(meeting_id)

    try do
      GenServer.call(pid, :snapshot, 15_000)
    catch
      :exit, {:timeout, _details} ->
        %{
          meeting: get_meeting!(meeting_id),
          publisher_connected: false
        }
    end
  end

  def claim_publisher(meeting_id, client_id) do
    claim_publisher(meeting_id, client_id, nil)
  end

  def claim_publisher(meeting_id, client_id, publisher_key) do
    call_server(meeting_id, {:claim_publisher, client_id, publisher_key})
  end

  def release_publisher(meeting_id, client_id) do
    call_server(meeting_id, {:release_publisher, client_id})
  end

  def track_viewer(meeting_id, client_id, pid \\ self()) do
    if meeting_exists?(meeting_id) do
      call_server(meeting_id, {:track_viewer, client_id, pid})
    else
      :ok
    end
  end

  def untrack_viewer(meeting_id, client_id) do
    if meeting_exists?(meeting_id) do
      call_server(meeting_id, {:untrack_viewer, client_id})
    else
      :ok
    end
  end

  def ingest_audio_chunk(meeting_id, payload, meta) do
    call_server(meeting_id, {:ingest_audio, payload, meta}, 15_000)
  end

  def request_summary(meeting_id, segment_ids, languages, mode) do
    call_server(meeting_id, {:request_summary, segment_ids, languages, mode}, 180_000)
  end

  def request_tts(meeting_id, voice_profile_id, source_type, source_ids) do
    voice_profile =
      get_voice_profile!(voice_profile_id)

    call_server(meeting_id, {:request_tts, voice_profile, source_type, source_ids}, 15_000)
  end

  def update_meeting_asr_language(meeting_id, asr_language) do
    normalized = Model.normalize_asr_language(asr_language)

    call_server(meeting_id, {:update_asr_language, normalized}, 15_000)
  end

  def end_meeting(meeting_id) do
    call_server(meeting_id, :end_meeting, 15_000)
  end

  def end_meeting_if_publisher(meeting_id, publisher_key) do
    case Store.load_meeting(meeting_id) do
      nil ->
        {:error, :not_found}

      meeting ->
        if publisher?(meeting, publisher_key) do
          end_meeting(meeting_id)
        else
          {:error, :not_publisher}
        end
    end
  end

  def delete_meeting(meeting_id) do
    meeting = get_meeting!(meeting_id)

    if meeting.status != "ended" do
      {:error, :meeting_still_live}
    else
      maybe_stop_server(meeting_id)
      Store.delete_meeting(meeting)
      Phoenix.PubSub.broadcast(Kebin.PubSub, topic(meeting_id), {:meeting_deleted, meeting_id})
      broadcast_history()
      :ok
    end
  end

  def list_voice_profiles do
    Store.list_voice_profiles()
  end

  def get_settings do
    Store.load_settings()
  end

  def update_settings(attrs) do
    settings =
      get_settings()
      |> Map.merge(Enum.into(attrs, %{}))
      |> Store.save_settings()

    Phoenix.PubSub.broadcast(Kebin.PubSub, "settings", {:settings_updated, settings})
    settings
  end

  def create_voice_profile(attrs) do
    profile =
      attrs
      |> Model.new_voice_profile()
      |> Store.save_voice_profile()

    Phoenix.PubSub.broadcast(
      Kebin.PubSub,
      "voice_profiles",
      {:voice_profiles_updated, list_voice_profiles()}
    )

    profile
  end

  def get_voice_profile!(voice_profile_id) do
    list_voice_profiles()
    |> Enum.find(&(&1.id == voice_profile_id))
    |> case do
      nil -> raise "voice profile #{voice_profile_id} not found"
      profile -> profile
    end
  end

  def subscribe_history do
    Phoenix.PubSub.subscribe(Kebin.PubSub, @history_topic)
  end

  def subscribe_voice_profiles do
    Phoenix.PubSub.subscribe(Kebin.PubSub, "voice_profiles")
  end

  def subscribe_settings do
    Phoenix.PubSub.subscribe(Kebin.PubSub, "settings")
  end

  def subscribe(meeting_id) do
    Phoenix.PubSub.subscribe(Kebin.PubSub, topic(meeting_id))
  end

  def publisher?(meeting, publisher_key) do
    is_binary(meeting.publisher_key) and is_binary(publisher_key) and
      meeting.publisher_key == publisher_key
  end

  def topic(meeting_id), do: "meeting:#{meeting_id}"
  def via(meeting_id), do: {:via, Registry, {Kebin.MeetingRegistry, meeting_id}}

  def ensure_started(meeting_id) do
    case Registry.lookup(Kebin.MeetingRegistry, meeting_id) do
      [{pid, _value}] ->
        pid

      [] ->
        spec = {MeetingServer, meeting_id}

        case DynamicSupervisor.start_child(Kebin.MeetingSupervisor, spec) do
          {:ok, pid} ->
            pid

          {:error, {:already_started, pid}} ->
            pid

          {:error, reason} ->
            raise "failed to start meeting server #{meeting_id}: #{inspect(reason)}"
        end
    end
  end

  def broadcast_segment(meeting_id, segment, translation) do
    broadcast_and_refresh(meeting_id, {:segment, segment, translation})
  end

  def broadcast_summary(meeting_id, summary, job) do
    broadcast_and_refresh(meeting_id, {:summary, summary, job})
  end

  def broadcast_tts(meeting_id, artifact, job) do
    broadcast_and_refresh(meeting_id, {:tts, artifact, job})
  end

  def broadcast_runtime(meeting_id, runtime) do
    Phoenix.PubSub.broadcast(Kebin.PubSub, topic(meeting_id), {:runtime, runtime})
  end

  def broadcast_meeting(meeting) do
    Phoenix.PubSub.broadcast(Kebin.PubSub, topic(meeting.id), {:meeting_updated, meeting})
    broadcast_history()
  end

  defp broadcast_history do
    Phoenix.PubSub.broadcast(Kebin.PubSub, @history_topic, {:history_updated, list_meetings()})
  end

  defp call_server(meeting_id, message, timeout \\ 5_000) do
    meeting_id
    |> ensure_started()
    |> GenServer.call(message, timeout)
  end

  defp meeting_exists?(meeting_id), do: not is_nil(Store.load_meeting(meeting_id))

  defp maybe_stop_server(meeting_id) do
    case Registry.lookup(Kebin.MeetingRegistry, meeting_id) do
      [{pid, _value}] ->
        DynamicSupervisor.terminate_child(Kebin.MeetingSupervisor, pid)
        :ok

      [] ->
        :ok
    end
  end

  defp broadcast_and_refresh(meeting_id, event) do
    Phoenix.PubSub.broadcast(Kebin.PubSub, topic(meeting_id), event)
    broadcast_meeting(Store.load_meeting(meeting_id))
  end
end
