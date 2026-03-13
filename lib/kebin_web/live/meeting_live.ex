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
        publisher_debug_events: [],
        publisher_chunk_duration_ms: publisher_chunk_duration_ms(),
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

  def handle_event("publisher_debug", params, socket) do
    entry = normalize_publisher_debug(params)

    {:noreply,
     update(socket, :publisher_debug_events, fn events ->
       [entry | events] |> Enum.take(8)
     end)}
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
                    data-chunk-duration-ms={@publisher_chunk_duration_ms}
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

                    <div
                      :if={@publisher?}
                      class="mt-5 rounded-[1.3rem] border border-stone-900/10 bg-white/80 p-4 shadow-[0_10px_40px_rgba(28,25,23,0.08)]"
                    >
                      <div class="flex items-center justify-between gap-3">
                        <div>
                          <p class="text-xs font-semibold uppercase tracking-[0.2em] text-stone-500">
                            Live tuning
                          </p>
                          <p
                            data-role="tuning-summary"
                            class="mt-1 text-sm font-medium text-stone-800"
                          >
                            Boost 1.0x · Gate Normal
                          </p>
                        </div>

                        <button
                          type="button"
                          data-action="reset-tuning"
                          class="rounded-full border border-stone-900/10 px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.16em] text-stone-600 transition hover:border-stone-900/20 hover:text-stone-900"
                        >
                          Reset
                        </button>
                      </div>

                      <div class="mt-4 grid gap-4">
                        <label class="space-y-2" for="publisher-boost">
                          <div class="flex items-center justify-between gap-3 text-sm text-stone-700">
                            <span class="font-medium">Mic boost</span>
                            <span data-role="boost-value" class="font-semibold text-stone-900">
                              1.0x
                            </span>
                          </div>
                          <input
                            id="publisher-boost"
                            data-role="boost-input"
                            type="range"
                            min="1"
                            max="3"
                            step="0.1"
                            value="1"
                            class="h-2 w-full cursor-pointer appearance-none rounded-full bg-stone-200 accent-stone-900"
                          />
                          <p class="text-xs leading-5 text-stone-500">
                            Raise this when speakers are faint. Too much boost will also lift room noise.
                          </p>
                        </label>

                        <label class="space-y-2" for="publisher-gate">
                          <div class="flex items-center justify-between gap-3 text-sm text-stone-700">
                            <span class="font-medium">Noise gate</span>
                            <span data-role="gate-value" class="font-semibold text-stone-900">
                              Normal
                            </span>
                          </div>
                          <input
                            id="publisher-gate"
                            data-role="gate-input"
                            type="range"
                            min="0"
                            max="100"
                            step="1"
                            value="50"
                            class="h-2 w-full cursor-pointer appearance-none rounded-full bg-stone-200 accent-stone-900"
                          />
                          <p class="text-xs leading-5 text-stone-500">
                            Lower this for quiet voices. Raise it when the room keeps generating ghost words.
                          </p>
                        </label>
                      </div>
                    </div>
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
                  <div :if={@publisher?} class="status-line">
                    <span class="status-label">Capture window</span>
                    <span class="status-value">{format_duration(@publisher_chunk_duration_ms)}</span>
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

                  <div
                    :if={@publisher?}
                    class="mt-6 rounded-[1.4rem] border border-stone-900/10 bg-stone-950 px-4 py-4 text-stone-50"
                  >
                    <div class="flex items-center justify-between gap-3">
                      <p class="text-xs font-semibold uppercase tracking-[0.24em] text-stone-300">
                        ASR debug
                      </p>
                      <span class="rounded-full bg-white/10 px-3 py-1 text-[11px] font-semibold uppercase tracking-[0.18em] text-stone-200">
                        Last {Enum.count(@publisher_debug_events)}
                      </span>
                    </div>

                    <div class="mt-4 space-y-3">
                      <article
                        :for={entry <- @publisher_debug_events}
                        class="rounded-[1.1rem] border border-white/10 bg-white/5 px-3 py-3"
                      >
                        <div class="flex flex-wrap items-center justify-between gap-2">
                          <p class="text-xs font-semibold uppercase tracking-[0.18em] text-stone-200">
                            Chunk {entry.chunk_index} · {debug_stage_label(entry.stage)}
                          </p>
                          <p class="text-[11px] text-stone-400">
                            {format_duration(entry.duration_ms)} · {entry.sample_rate} Hz · {entry.bytes} B · Boost {format_gain(
                              entry.input_gain
                            )} · Gate {format_gate(entry.noise_gate)}
                          </p>
                        </div>
                        <p class="mt-2 text-sm leading-6 text-stone-100">
                          {debug_message(entry)}
                        </p>
                        <p class="mt-2 text-[11px] uppercase tracking-[0.16em] text-stone-400">
                          RMS {format_audio_level(entry.rms_level)} · Peak {format_audio_level(
                            entry.peak_level
                          )} · Active {format_ratio(entry.active_ratio)}
                        </p>
                        <p
                          :if={entry.text}
                          class="mt-3 rounded-[0.9rem] bg-black/20 px-3 py-2 font-mono text-xs leading-5 text-stone-100"
                        >
                          {entry.text}
                        </p>
                      </article>

                      <div
                        :if={@publisher_debug_events == []}
                        class="rounded-[1rem] border border-dashed border-white/15 px-3 py-3 text-sm leading-6 text-stone-300"
                      >
                        Chunk metrics and transcript previews appear here once local capture starts.
                      </div>
                    </div>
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

  defp debug_stage_label("captured"), do: "queued"
  defp debug_stage_label("error"), do: "error"
  defp debug_stage_label("ignored"), do: "ignored"
  defp debug_stage_label("skipped_silence"), do: "silence-gated"
  defp debug_stage_label("transcribed"), do: "accepted"
  defp debug_stage_label(_stage), do: "update"

  defp debug_message(entry) do
    cond do
      entry.message not in [nil, ""] and entry.reason not in [nil, ""] ->
        "#{entry.message} (#{entry.reason})"

      entry.message not in [nil, ""] ->
        entry.message

      entry.reason not in [nil, ""] ->
        entry.reason

      true ->
        "No debug message."
    end
  end

  defp format_span(started_at_ms, ended_at_ms) do
    "#{format_ms(started_at_ms)} - #{format_ms(ended_at_ms)}"
  end

  defp format_duration(ms) when is_integer(ms), do: "#{Float.round(ms / 1000, 1)}s"
  defp format_duration(_ms), do: "-"

  defp format_audio_level(nil), do: "-"

  defp format_audio_level(level) do
    "#{Float.round(level * 100, 2)}%"
  end

  defp format_gain(nil), do: "-"
  defp format_gain(gain), do: "#{Float.round(gain, 1)}x"

  defp format_gate(nil), do: "-"
  defp format_gate(gate) when gate <= 25, do: "Open"
  defp format_gate(gate) when gate <= 45, do: "Soft"
  defp format_gate(gate) when gate <= 65, do: "Normal"
  defp format_gate(gate) when gate <= 85, do: "Firm"
  defp format_gate(_gate), do: "Strict"

  defp format_ratio(nil), do: "-"

  defp format_ratio(ratio) do
    "#{Float.round(ratio * 100, 2)}%"
  end

  defp format_ms(ms) do
    total = div(ms, 1000)
    minutes = div(total, 60)
    seconds = rem(total, 60)
    :io_lib.format("~2..0B:~2..0B", [minutes, seconds]) |> IO.iodata_to_binary()
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil

  defp blank_to_nil(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: String.trim(value))

  defp normalize_publisher_debug(params) do
    %{
      active_ratio: parse_float(params["active_ratio"]),
      bytes: parse_integer(params["bytes"]),
      chunk_index: parse_integer(params["chunk_index"]),
      duration_ms: parse_integer(params["duration_ms"]),
      frame_count: parse_integer(params["frame_count"]),
      input_gain: parse_float(params["input_gain"]),
      message: blank_to_nil(params["message"]),
      noise_gate: parse_integer(params["noise_gate"]),
      peak_level: parse_float(params["peak_level"]),
      reason: blank_to_nil(params["reason"]),
      rms_level: parse_float(params["rms_level"]),
      sample_rate: parse_integer(params["sample_rate"]),
      stage: blank_to_nil(params["stage"]) || "update",
      text: blank_to_nil(params["text"])
    }
  end

  defp parse_integer(nil), do: nil
  defp parse_integer(value) when is_integer(value), do: value

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, ""} -> parsed
      _other -> nil
    end
  end

  defp parse_integer(_value), do: nil

  defp parse_float(nil), do: nil
  defp parse_float(value) when is_float(value), do: value
  defp parse_float(value) when is_integer(value), do: value / 1

  defp parse_float(value) when is_binary(value) do
    case Float.parse(value) do
      {parsed, ""} -> parsed
      _other -> nil
    end
  end

  defp parse_float(_value), do: nil

  defp publisher_chunk_duration_ms, do: 5_400

  defp unique_client_id do
    :crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false)
  end
end
