defmodule KebinWeb.MeetingLive do
  use KebinWeb, :live_view

  alias Kebin.Meetings

  @impl true
  def mount(%{"id" => meeting_id}, _session, socket) do
    snapshot = Meetings.meeting_snapshot(meeting_id)
    settings = Meetings.get_settings()
    voice_profiles = Meetings.list_voice_profiles()

    socket =
      socket
      |> assign_snapshot(snapshot)
      |> assign(
        page_title: "Meeting #{meeting_id}",
        publisher_status: "idle",
        publisher_message: "Ready to start local transcription.",
        publisher_client_id: unique_client_id(),
        publisher_key: nil,
        publisher?: false,
        summary_loading: false,
        settings: settings,
        voice_profiles: voice_profiles
      )
      |> assign_replay_form()
      |> assign_asr_form()

    if connected?(socket) do
      Meetings.subscribe(meeting_id)
      Meetings.subscribe_voice_profiles()
      Meetings.subscribe_settings()
    end

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    meeting = Meetings.get_meeting!(socket.assigns.meeting.id)
    publisher_key = blank_to_nil(params["publisher_key"])
    publisher? = Meetings.publisher?(meeting, publisher_key)

    {:noreply,
     socket
     |> assign_meeting(meeting)
     |> assign(:publisher_key, if(publisher?, do: publisher_key))
     |> assign(:publisher?, publisher?)}
  end

  @impl true
  def terminate(_reason, socket) do
    if socket.assigns[:publisher?] && socket.assigns[:meeting] &&
         socket.assigns.meeting.status == "live" do
      Meetings.end_meeting_if_publisher(socket.assigns.meeting.id, socket.assigns.publisher_key)
    end

    :ok
  end

  @impl true
  def handle_event("publisher_status", %{"state" => state, "message" => message}, socket) do
    {:noreply, assign(socket, publisher_status: state, publisher_message: message)}
  end

  def handle_event("request_summary", _params, socket) do
    cond do
      socket.assigns.meeting.status != "ended" ->
        {:noreply, put_flash(socket, :error, "Finish the meeting first.")}

      socket.assigns.summary_loading ->
        {:noreply, socket}

      true ->
        meeting_id = socket.assigns.meeting.id
        languages = summary_languages(socket.assigns.settings)

        {:noreply,
         socket
         |> assign(:summary_loading, true)
         |> start_async(:request_summary, fn ->
           Meetings.request_summary(meeting_id, [], languages, "full")
         end)}
    end
  end

  def handle_event("end_meeting", _params, socket) do
    if socket.assigns.publisher? do
      {:ok, _meeting} = Meetings.end_meeting(socket.assigns.meeting.id)
      {:noreply, put_flash(socket, :info, "Meeting archived. Transcript is now read-only.")}
    else
      {:noreply, put_flash(socket, :error, "Only the publisher can finish this meeting.")}
    end
  end

  def handle_event("update_replay", %{"replay" => params}, socket) do
    {:noreply, assign(socket, :replay_form, replay_form(params))}
  end

  def handle_event(
        "update_asr_language",
        %{"meeting_asr" => %{"asr_language" => asr_language}},
        socket
      ) do
    if socket.assigns.publisher? and socket.assigns.meeting.status == "live" do
      {:ok, meeting} =
        Meetings.update_meeting_asr_language(socket.assigns.meeting.id, asr_language)

      {:noreply,
       socket
       |> assign_meeting(meeting)
       |> put_flash(:info, "Speech recognition language updated.")}
    else
      {:noreply, put_flash(socket, :error, "Only the live publisher can change this setting.")}
    end
  end

  def handle_event("generate_meeting_tts", %{"replay" => params}, socket) do
    language = params["language"]
    voice_profile_id = blank_to_nil(params["voice_profile_id"])

    cond do
      socket.assigns.meeting.status != "ended" ->
        {:noreply, put_flash(socket, :error, "Finish the meeting first.")}

      is_nil(voice_profile_id) ->
        {:noreply, put_flash(socket, :error, "Pick a voice profile from settings first.")}

      true ->
        {:ok, _artifact} =
          Meetings.request_tts(
            socket.assigns.meeting.id,
            voice_profile_id,
            "meeting-#{language}",
            []
          )

        {:noreply,
         socket
         |> assign(:replay_form, replay_form(params))
         |> put_flash(:info, "Generated #{language_label(language)} replay audio.")}
    end
  end

  @impl true
  def handle_info({:meeting_updated, meeting}, socket) do
    {:noreply, assign_meeting(socket, meeting)}
  end

  def handle_info({:runtime, runtime}, socket) do
    {:noreply, assign(socket, :publisher_connected, runtime.publisher_connected)}
  end

  def handle_info({:voice_profiles_updated, voice_profiles}, socket) do
    {:noreply, socket |> assign(:voice_profiles, voice_profiles) |> assign_replay_form()}
  end

  def handle_info({:settings_updated, settings}, socket) do
    {:noreply, socket |> assign(:settings, settings) |> assign_replay_form()}
  end

  def handle_info({event, _record, _payload}, socket) when event in [:segment, :summary, :tts] do
    {:noreply, refresh_meeting(socket)}
  end

  @impl true
  def handle_async(:request_summary, {:ok, {:ok, _summaries}}, socket) do
    {:noreply, summary_finished(socket, :info, "Meeting summary generated.")}
  end

  def handle_async(:request_summary, {:ok, {:error, :meeting_still_live}}, socket) do
    {:noreply, summary_finished(socket, :error, "Finish the meeting first.")}
  end

  def handle_async(:request_summary, {:exit, reason}, socket) do
    {:noreply, summary_finished(socket, :error, "Summary generation failed: #{inspect(reason)}")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="meeting-shell min-h-screen px-4 py-6 sm:px-6 lg:px-10">
      <Layouts.flash_group flash={@flash} />
      <main class="mx-auto flex max-w-7xl flex-col gap-6">
        <section class="paper-panel rounded-[2.2rem] px-6 py-6 lg:px-8">
          <div class="flex flex-col gap-6 xl:flex-row xl:items-end xl:justify-between">
            <div class="space-y-4">
              <div class="flex flex-wrap gap-4">
                <.link navigate={~p"/"} class="eyebrow-link">Lobby</.link>
                <.link navigate={~p"/settings"} class="eyebrow-link">Settings</.link>
              </div>
              <div class="flex flex-wrap items-center gap-3">
                <h1 class="display-title">{@meeting.title}</h1>
                <span class={status_badge(@meeting.status)}>{status_label(@meeting.status)}</span>
                <span class={role_badge(@publisher?)}>
                  {if @publisher?, do: "Publisher", else: "Viewer"}
                </span>
              </div>
              <p class="max-w-3xl text-sm leading-7 text-stone-700">
                {meeting_caption(@meeting.status, @publisher?)}
              </p>
            </div>

            <div
              class="id-card"
              id="meeting-id-card"
              phx-hook="CopyMeetingId"
              data-copy-value={@meeting.id}
            >
              <p class="id-card-label">meet id</p>
              <div class="id-card-row">
                <span class="id-card-value">{@meeting.id}</span>
                <button type="button" data-action="copy-id" class="copy-pill">Copy</button>
              </div>
              <p class="mt-3 text-xs leading-5 text-stone-500">
                Share this ID with viewers. Global language and voice profiles are managed from Settings.
              </p>
            </div>
          </div>
        </section>

        <section class="grid gap-6 xl:grid-cols-[1.45fr_0.8fr]">
          <div class="flex flex-col gap-6">
            <section class="paper-panel rounded-[2.2rem] px-6 py-6 lg:px-8">
              <div class="grid gap-5 lg:grid-cols-[1.15fr_0.85fr]">
                <div class="control-stage">
                  <p class="control-kicker">Transcription Control</p>
                  <h2 class="control-title">
                    {if @meeting.status == "ended", do: "Meeting archived", else: "Live transcription"}
                  </h2>
                  <p class="control-copy">{@publisher_message}</p>

                  <div
                    id="publisher-hook"
                    phx-hook="MeetingPublisher"
                    data-is-publisher={to_string(@publisher?)}
                    data-publisher-key={@publisher_key || ""}
                    data-client-id={@publisher_client_id}
                    data-meeting-id={@meeting.id}
                    data-meeting-status={@meeting.status}
                    class="mt-6"
                  >
                    <button
                      type="button"
                      data-action="toggle-capture"
                      class="capture-button"
                      disabled={!@publisher? || @meeting.status == "ended"}
                    >
                      <span class={[
                        "signal-dot",
                        @publisher_status == "capturing" && "live",
                        @publisher_status != "capturing" && "idle"
                      ]}>
                      </span>
                      <span data-role="capture-label">
                        {capture_label(@publisher?, @meeting.status, @publisher_status)}
                      </span>
                    </button>
                  </div>
                </div>

                <div class="status-panel">
                  <div class="status-line">
                    <span class="status-label">Publisher stream</span>
                    <span class={runtime_badge(@publisher_connected)}>
                      {if @publisher_connected, do: "connected", else: "idle"}
                    </span>
                  </div>
                  <div class="status-line">
                    <span class="status-label">Spoken language</span>
                    <span class="status-value text-base">
                      {language_label(@meeting.asr_language)}
                    </span>
                  </div>
                  <div class="status-line">
                    <span class="status-label">Translation target</span>
                    <span class="status-value text-base">
                      {language_label(display_translation_language(@meeting, @settings))}
                    </span>
                  </div>
                  <div class="status-line">
                    <span class="status-label">Transcript segments</span>
                    <span class="status-value">{Enum.count(@meeting.transcript_segments)}</span>
                  </div>
                  <div class="status-line">
                    <span class="status-label">Replay clips</span>
                    <span class="status-value">{Enum.count(@meeting.tts_artifacts)}</span>
                  </div>

                  <.button
                    :if={@meeting.status == "live" && @publisher?}
                    phx-click="end_meeting"
                    class="btn mt-6 w-full border-none bg-[#b93822] text-white hover:bg-[#8e2616]"
                  >
                    Finish Meet
                  </.button>

                  <.form
                    :if={@meeting.status == "live" && @publisher?}
                    for={@asr_form}
                    id="meeting-asr-form"
                    phx-change="update_asr_language"
                    class="mt-4 space-y-3"
                  >
                    <.input
                      field={@asr_form[:asr_language]}
                      type="select"
                      label="Speech recognition language"
                      options={asr_language_options()}
                      class="select select-bordered w-full bg-white"
                    />
                  </.form>

                  <div
                    :if={@meeting.status == "live" && !@publisher?}
                    class="mt-6 rounded-[1.3rem] border border-dashed border-stone-900/15 bg-white/70 px-4 py-4 text-sm leading-6 text-stone-600"
                  >
                    Only the publisher can close a live meeting. If the publisher leaves this page, the meeting is archived automatically.
                  </div>
                </div>
              </div>
            </section>

            <section class="paper-panel rounded-[2.2rem] px-6 py-6 lg:px-8">
              <div class="flex items-end justify-between gap-4">
                <div>
                  <p class="section-kicker">Transcript</p>
                  <h2 class="section-title">English first, translation underneath</h2>
                </div>
                <p class="text-sm uppercase tracking-[0.24em] text-stone-500">
                  {if @meeting.status == "live", do: "Updating live", else: "Archived"}
                </p>
              </div>

              <div class="mt-6 space-y-3">
                <article :for={segment <- @meeting.transcript_segments} class="transcript-card">
                  <div class="flex items-center justify-between gap-3">
                    <p class="transcript-meta">Segment {segment.sequence}</p>
                    <p class="transcript-meta">
                      {format_span(segment.started_at_ms, segment.ended_at_ms)}
                    </p>
                  </div>
                  <p class="transcript-en">{segment.text}</p>
                  <div class="translation-block">
                    <p class="translation-label">
                      {language_label(display_translation_language(@meeting, @settings))}
                    </p>
                    <p class="translation-text">{translation_for(@meeting, segment.id)}</p>
                  </div>
                </article>

                <div :if={@meeting.transcript_segments == []} class="empty-card">
                  Start transcription from the publisher device to begin filling the transcript.
                </div>
              </div>
            </section>
          </div>

          <aside class="flex flex-col gap-6">
            <section class="paper-panel rounded-[2.2rem] px-6 py-6 lg:px-8">
              <div class="flex items-end justify-between gap-4">
                <div>
                  <p class="section-kicker">Summary</p>
                  <h2 class="section-title">Whole meeting only</h2>
                </div>
                <.button
                  :if={@meeting.status == "ended"}
                  phx-click="request_summary"
                  disabled={@summary_loading}
                  class="btn bg-stone-900 text-white hover:bg-stone-700"
                >
                  {summary_button_label(@meeting.summaries, @summary_loading)}
                </.button>
              </div>

              <div :if={@meeting.status == "live"} class="empty-card mt-5">
                Summary becomes available after the meeting is archived.
              </div>

              <div :if={@meeting.status == "ended"} class="mt-5 space-y-3">
                <div
                  :for={summary <- Enum.sort_by(@meeting.summaries, &summary_order/1)}
                  class="summary-card"
                >
                  <div class="flex items-center justify-between gap-3">
                    <p class="font-semibold text-stone-900">
                      {summary_language_label(summary.language)}
                    </p>
                    <span class="summary-chip">{summary.mode}</span>
                  </div>
                  <pre class="summary-body">{summary.text}</pre>
                </div>
                <div :if={@meeting.summaries == []} class="empty-card">No summary yet.</div>
              </div>
            </section>

            <section
              :if={@meeting.status == "ended"}
              class="paper-panel rounded-[2.2rem] px-6 py-6 lg:px-8"
            >
              <div class="flex items-end justify-between gap-4">
                <div>
                  <p class="section-kicker">Listen</p>
                  <h2 class="section-title">Replay the full meeting</h2>
                </div>
                <.link navigate={~p"/settings"} class="tiny-action">Settings</.link>
              </div>

              <.form
                for={@replay_form}
                phx-change="update_replay"
                phx-submit="generate_meeting_tts"
                class="mt-5 space-y-4"
              >
                <.input
                  field={@replay_form[:language]}
                  type="select"
                  label="Language"
                  options={replay_language_options(@settings)}
                  class="select select-bordered w-full bg-white"
                />
                <.input
                  field={@replay_form[:voice_profile_id]}
                  type="select"
                  label="Voice profile"
                  prompt="Choose a saved voice profile"
                  options={voice_profile_options(@voice_profiles)}
                  class="select select-bordered w-full bg-white"
                />
                <.button
                  class="btn w-full border-none bg-[var(--ember)] text-white hover:bg-[var(--oxide)]"
                  disabled={@voice_profiles == []}
                >
                  Listen To The Meet
                </.button>
              </.form>

              <div :if={@voice_profiles == []} class="empty-card mt-5">
                No voice profiles available. Add one from Settings.
              </div>

              <div class="mt-5 space-y-3">
                <div :for={artifact <- Enum.reverse(@meeting.tts_artifacts)} class="summary-card">
                  <div class="flex items-center justify-between gap-3">
                    <p class="font-semibold text-stone-900">{tts_label(artifact.source_type)}</p>
                    <span class="summary-chip">{div(artifact.duration_ms, 1000)}s</span>
                  </div>
                  <audio class="mt-4 w-full" controls src={artifact.audio_url}></audio>
                </div>
                <div :if={@meeting.tts_artifacts == []} class="empty-card">
                  Generate a replay after choosing a voice profile and language.
                </div>
              </div>
            </section>
          </aside>
        </section>
      </main>
    </div>
    """
  end

  defp assign_snapshot(socket, snapshot) do
    assign(socket,
      meeting: snapshot.meeting,
      publisher_connected: snapshot.publisher_connected
    )
  end

  defp assign_meeting(socket, meeting) do
    socket
    |> assign(:meeting, meeting)
    |> assign_replay_form()
    |> assign_asr_form()
  end

  defp assign_replay_form(socket) do
    current =
      socket.assigns[:replay_form]
      |> case do
        nil -> %{}
        form -> form.params || %{}
      end

    language = current["language"] || default_replay_language(socket.assigns.settings)

    voice_profile_id =
      current["voice_profile_id"] || default_voice_profile_id(socket.assigns.voice_profiles)

    assign(
      socket,
      :replay_form,
      replay_form(%{"language" => language, "voice_profile_id" => voice_profile_id})
    )
  end

  defp assign_asr_form(socket) do
    assign(
      socket,
      :asr_form,
      to_form(%{"asr_language" => socket.assigns.meeting.asr_language}, as: :meeting_asr)
    )
  end

  defp replay_form(params), do: to_form(params, as: :replay)

  defp default_replay_language(settings), do: settings.preferred_translation_language
  defp default_voice_profile_id([]), do: nil
  defp default_voice_profile_id([profile | _rest]), do: profile.id

  defp display_translation_language(meeting, settings) do
    case List.first(meeting.translation_segments) do
      nil -> settings.preferred_translation_language
      segment -> segment.language
    end
  end

  defp replay_language_options(settings) do
    preferred = settings.preferred_translation_language
    languages = Enum.uniq([preferred, "en"])
    Enum.map(languages, &{language_label(&1), &1})
  end

  defp asr_language_options do
    Meetings.Model.asr_languages()
    |> Enum.map(&{language_label(&1), &1})
  end

  defp voice_profile_options(voice_profiles) do
    Enum.map(voice_profiles, &{"#{&1.name} (#{&1.original_file_name})", &1.id})
  end

  defp summary_languages(settings) do
    Enum.uniq(["en", settings.preferred_translation_language])
  end

  defp status_label("ended"), do: "Archived"
  defp status_label(_status), do: "Ongoing"

  defp capture_label(false, _meeting_status, _publisher_status), do: "Viewer mode"
  defp capture_label(_publisher, "ended", _publisher_status), do: "Meeting closed"
  defp capture_label(true, _meeting_status, "capturing"), do: "Pause transcription"
  defp capture_label(true, _meeting_status, _publisher_status), do: "Start transcription"

  defp meeting_caption("ended", _publisher?) do
    "This room is archived. Transcript, translation, summary, and replay stay available in read-only mode."
  end

  defp meeting_caption("live", true) do
    "You created this meeting. Start or pause transcription here, copy the meet ID for viewers, and finish the meeting when the discussion is done."
  end

  defp meeting_caption("live", false) do
    "You joined as a viewer. Live transcript and translation update here while the publisher keeps the room open."
  end

  defp translation_for(meeting, transcript_segment_id) do
    meeting.translation_segments
    |> Enum.find(&(&1.transcript_segment_id == transcript_segment_id))
    |> case do
      nil -> "Translation pending."
      translation -> translation.text
    end
  end

  defp summary_language_label("ko"), do: "Korean summary"
  defp summary_language_label("ja"), do: "Japanese summary"
  defp summary_language_label("zh"), do: "Chinese summary"
  defp summary_language_label(_language), do: "English summary"

  defp summary_order(summary), do: if(summary.language == "en", do: 0, else: 1)

  defp summary_button_label(_summaries, true), do: "Generating..."
  defp summary_button_label([], false), do: "Generate"
  defp summary_button_label(_summaries, false), do: "Refresh"

  defp refresh_meeting(socket) do
    socket.assigns.meeting.id
    |> Meetings.get_meeting!()
    |> then(&assign_meeting(socket, &1))
  end

  defp summary_finished(socket, kind, message) do
    socket
    |> assign(:summary_loading, false)
    |> put_flash(kind, message)
  end

  defp tts_label("meeting-ko"), do: "Korean meeting replay"
  defp tts_label("meeting-ja"), do: "Japanese meeting replay"
  defp tts_label("meeting-zh"), do: "Chinese meeting replay"
  defp tts_label("meeting-en"), do: "English meeting replay"
  defp tts_label(other), do: other

  defp language_label("ko"), do: "Korean"
  defp language_label("ja"), do: "Japanese"
  defp language_label("zh"), do: "Chinese"
  defp language_label(_language), do: "English"

  defp status_badge("ended"), do: "status-badge archived"
  defp status_badge(_status), do: "status-badge live"

  defp role_badge(true), do: "status-badge owner"
  defp role_badge(false), do: "status-badge viewer"

  defp runtime_badge(true), do: "summary-chip active"
  defp runtime_badge(false), do: "summary-chip"

  defp format_span(started_at_ms, ended_at_ms) do
    "#{format_ms(started_at_ms)} - #{format_ms(ended_at_ms)}"
  end

  defp format_ms(ms) do
    total = div(ms, 1000)
    minutes = div(total, 60)
    seconds = rem(total, 60)
    :io_lib.format("~2..0B:~2..0B", [minutes, seconds]) |> IO.iodata_to_binary()
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: String.trim(value)

  defp unique_client_id do
    :crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false)
  end
end
