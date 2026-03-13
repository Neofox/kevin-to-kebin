defmodule Kebin.Meetings.Store do
  @moduledoc false

  alias Kebin.Meetings.Model

  def list_meetings do
    meetings_dir()
    |> File.mkdir_p!()
    |> then(fn _ -> Path.join(meetings_dir(), "*.json") end)
    |> Path.wildcard()
    |> Enum.map(&load_meeting_from_path/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.sort_by(& &1.updated_at, :desc)
  end

  def load_meeting(id) do
    path = meeting_path(id)

    if File.exists?(path) do
      load_meeting_from_path(path)
    end
  end

  def save_meeting(meeting) do
    File.mkdir_p!(meetings_dir())
    File.write!(meeting_path(meeting.id), Jason.encode_to_iodata!(meeting, pretty: true))
    meeting
  end

  def delete_meeting(meeting) do
    meeting
    |> Map.get(:tts_artifacts, [])
    |> Enum.each(&delete_generated_audio/1)

    case File.rm(meeting_path(meeting.id)) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> raise "failed to delete meeting #{meeting.id}: #{inspect(reason)}"
    end
  end

  def list_voice_profiles do
    ensure_dirs!()

    voice_profiles_path()
    |> read_json([])
    |> Enum.map(&Model.normalize_voice_profile/1)
    |> Enum.sort_by(& &1.created_at, :desc)
  end

  def save_voice_profile(profile) do
    profiles =
      list_voice_profiles()
      |> Enum.reject(&(&1.id == profile.id))
      |> Kernel.++([profile])

    File.write!(voice_profiles_path(), Jason.encode_to_iodata!(profiles, pretty: true))
    profile
  end

  def load_settings do
    ensure_dirs!()

    settings_path()
    |> read_json(Model.default_settings())
    |> Model.normalize_settings()
  end

  def save_settings(settings) do
    normalized =
      settings
      |> Enum.into(%{})
      |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> then(&Model.normalize_settings(&1))

    File.write!(settings_path(), Jason.encode_to_iodata!(normalized, pretty: true))
    normalized
  end

  def persist_upload(tmp_path, original_name) do
    ensure_dirs!()
    extension = Path.extname(original_name)
    stored_name = "#{System.system_time(:millisecond)}#{extension}"
    dest = Path.join(voice_uploads_dir(), stored_name)
    File.cp!(tmp_path, dest)
    stored_name
  end

  def write_generated_audio(file_name, binary) do
    ensure_dirs!()
    dest = Path.join(generated_audio_dir(), file_name)
    File.write!(dest, binary)
    "/generated_audio/#{file_name}"
  end

  def ensure_dirs! do
    File.mkdir_p!(meetings_dir())
    File.mkdir_p!(voice_uploads_dir())
    File.mkdir_p!(generated_audio_dir())
  end

  defp load_meeting_from_path(path) do
    path
    |> read_json(nil)
    |> case do
      nil -> nil
      raw -> Model.normalize_meeting(raw)
    end
  end

  defp read_json(path, fallback) do
    case File.read(path) do
      {:ok, body} ->
        Jason.decode!(body)

      {:error, _reason} ->
        fallback
    end
  end

  defp meeting_path(id), do: Path.join(meetings_dir(), "#{id}.json")
  defp meetings_dir, do: config!(:storage_root) |> Path.join("meetings")
  defp voice_profiles_path, do: config!(:storage_root) |> Path.join("voice_profiles.json")
  defp settings_path, do: config!(:storage_root) |> Path.join("settings.json")
  defp voice_uploads_dir, do: config!(:voice_upload_dir)
  defp generated_audio_dir, do: config!(:generated_audio_dir)

  defp delete_generated_audio(%{audio_url: audio_url}) when is_binary(audio_url) do
    audio_url
    |> Path.basename()
    |> then(&Path.join(generated_audio_dir(), &1))
    |> File.rm()
    |> case do
      :ok ->
        :ok

      {:error, :enoent} ->
        :ok

      {:error, reason} ->
        raise "failed to delete generated audio #{audio_url}: #{inspect(reason)}"
    end
  end

  defp delete_generated_audio(_artifact), do: :ok

  defp config!(key), do: Application.fetch_env!(:kebin, key)
end
