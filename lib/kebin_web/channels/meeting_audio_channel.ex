defmodule KebinWeb.MeetingAudioChannel do
  use Phoenix.Channel

  alias Kebin.Meetings

  @impl true
  def join("audio:" <> meeting_id, _payload, socket) do
    {:ok, assign(socket, :meeting_id, meeting_id)}
  end

  @impl true
  def handle_in(
        "claim_publisher",
        %{"client_id" => client_id, "publisher_key" => publisher_key},
        socket
      ) do
    case Meetings.claim_publisher(socket.assigns.meeting_id, client_id, publisher_key) do
      {:ok, runtime} ->
        {:reply, {:ok, runtime}, assign(socket, :client_id, client_id)}

      {:error, :publisher_taken} ->
        {:reply, {:error, %{reason: "publisher_taken"}}, socket}

      {:error, :not_publisher} ->
        {:reply, {:error, %{reason: "not_publisher"}}, socket}
    end
  end

  def handle_in("audio_chunk", %{"payload" => encoded_payload} = payload, socket) do
    with client_id when not is_nil(client_id) <- socket.assigns[:client_id],
         {:ok, binary} <- Base.decode64(encoded_payload),
         {:ok, segment} <-
           Meetings.ingest_audio_chunk(socket.assigns.meeting_id, binary, payload) do
      {:reply,
       {:ok,
        %{
          segment_id: segment.id,
          sequence: segment.sequence,
          text: segment.text
        }}, socket}
    else
      nil ->
        {:reply, {:error, %{reason: "publisher_not_claimed"}}, socket}

      :ignored ->
        {:reply, {:ok, %{ignored: true}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: inspect(reason)}}, socket}

      :error ->
        {:reply, {:error, %{reason: "invalid_payload"}}, socket}
    end
  end

  @impl true
  def terminate(_reason, socket) do
    if client_id = socket.assigns[:client_id] do
      Meetings.release_publisher(socket.assigns.meeting_id, client_id)
    end

    :ok
  end
end
