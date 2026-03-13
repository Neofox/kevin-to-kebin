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
        publisher_debug_event: nil,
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
      Meetings.track_viewer(socket.assigns.meeting.id, socket.assigns.publisher_client_id, self())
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
    if socket.assigns[:meeting] && socket.assigns[:publisher_client_id] do
      Meetings.untrack_viewer(socket.assigns.meeting.id, socket.assigns.publisher_client_id)
    end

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
    {:noreply, assign(socket, :publisher_debug_event, entry)}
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

  def handle_event("delete_meeting", _params, socket) do
    case Meetings.delete_meeting(socket.assigns.meeting.id) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Archived meeting deleted.")
         |> push_navigate(to: ~p"/")}

      {:error, :meeting_still_live} ->
        {:noreply, put_flash(socket, :error, "Finish the meeting before deleting it.")}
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

  def handle_info({:meeting_deleted, _meeting_id}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, "Meeting was deleted.")
     |> push_navigate(to: ~p"/")}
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
    <Layouts.app flash={@flash}>
      <div class="mx-auto flex min-h-screen max-w-6xl flex-col gap-6 px-4 py-4 sm:px-6 lg:h-dvh lg:min-h-0 lg:overflow-hidden lg:px-8">
        <header class="shrink-0 flex flex-col gap-4 border-b border-base-300 pb-4">
          <div class="flex flex-wrap items-start justify-between gap-4">
            <div class="space-y-3">
              <div class="flex flex-wrap items-center gap-2">
                <.link navigate={~p"/"} class="btn btn-xs btn-ghost sm:btn-sm">
                  <.icon name="hero-arrow-left" class="size-4" /> Lobby
                </.link>
                <.link navigate={~p"/settings"} class="btn btn-xs btn-ghost sm:btn-sm">
                  <.icon name="hero-cog-6-tooth" class="size-4" /> Settings
                </.link>
              </div>

              <div>
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                  Meeting
                </p>
                <h1 class="mt-2 text-3xl font-semibold tracking-tight text-base-content sm:text-4xl">
                  {@meeting.title}
                </h1>
              </div>

              <div class="flex flex-wrap gap-2">
                <span class={status_badge(@meeting.status)}>{status_label(@meeting.status)}</span>
                <span class={role_badge(@publisher?)}>
                  {if @publisher?, do: "Publisher", else: "Viewer"}
                </span>
                <span class={runtime_badge(@publisher_connected)}>
                  {if @publisher_connected, do: "Publisher connected", else: "Publisher idle"}
                </span>
              </div>
            </div>

            <div
              id="meeting-id-card"
              class="w-full max-w-sm rounded-box border border-base-300 bg-base-100 p-4"
              phx-hook="CopyMeetingId"
              phx-update="ignore"
              data-copy-value={@meeting.id}
            >
              <div class="flex items-start justify-between gap-3">
                <div>
                  <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                    Meeting ID
                  </p>
                  <p class="mt-2 font-mono text-sm font-semibold text-base-content">{@meeting.id}</p>
                </div>
                <button type="button" data-action="copy-id" class="btn btn-xs btn-outline">
                  Copy
                </button>
              </div>
              <p class="mt-3 text-sm leading-6 text-base-content/65">
                Share this ID with viewers. Transcript and translation update here automatically while the room is live.
              </p>
            </div>
          </div>

          <p class="max-w-3xl text-sm leading-6 text-base-content/70">
            {meeting_caption(@meeting.status, @publisher?)}
          </p>
        </header>

        <main class="grid gap-6 lg:min-h-0 lg:flex-1 lg:grid-cols-[minmax(0,1.6fr)_minmax(18rem,0.9fr)]">
          <section class="flex min-h-[28rem] flex-col rounded-box border border-base-300 bg-base-100 lg:min-h-0 lg:h-full">
            <div class="flex items-start justify-between gap-4 border-b border-base-300 px-5 py-4">
              <div>
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                  Transcript
                </p>
                <h2 class="mt-2 text-xl font-semibold tracking-tight text-base-content">
                  English transcript with {language_label(
                    display_translation_language(@meeting, @settings)
                  )}
                </h2>
                <p class="mt-2 max-w-2xl text-sm leading-6 text-base-content/70">
                  The transcript is the primary view for viewers. English appears first, followed by the current translation.
                </p>
              </div>

              <span class={runtime_badge(@meeting.status == "live")}>
                {if @meeting.status == "live", do: "Updating live", else: "Read only"}
              </span>
            </div>

            <div
              id="transcript-feed"
              phx-hook="TranscriptFeed"
              data-live={to_string(@meeting.status == "live")}
              class="min-h-0 flex-1 overflow-y-auto"
            >
              <div :if={@meeting.transcript_segments == []} class="p-5">
                <div class="rounded-box border border-dashed border-base-300 px-4 py-4 text-sm leading-6 text-base-content/65">
                  {if @meeting.status == "live",
                    do: "Waiting for the publisher to start transcription.",
                    else: "No transcript was captured for this meeting."}
                </div>
              </div>

              <div :if={@meeting.transcript_segments != []} class="divide-y divide-base-300">
                <article :for={segment <- @meeting.transcript_segments} class="px-5 py-4">
                  <div class="flex flex-wrap items-center justify-between gap-2">
                    <p class="text-xs font-semibold uppercase tracking-[0.14em] text-base-content/50">
                      Segment {segment.sequence}
                    </p>
                    <p class="text-xs text-base-content/45">
                      {format_span(segment.started_at_ms, segment.ended_at_ms)}
                    </p>
                  </div>

                  <div class="mt-4 grid gap-6 lg:grid-cols-2 lg:gap-10">
                    <section>
                      <p class="text-xs font-semibold uppercase tracking-[0.14em] text-base-content/50">
                        English
                      </p>
                      <p class="transcript-line mt-2 text-base leading-7 font-medium text-base-content">
                        {segment.text}
                      </p>
                    </section>

                    <section class="lg:border-l lg:border-base-300 lg:pl-8">
                      <p class="text-xs font-semibold uppercase tracking-[0.14em] text-base-content/50">
                        {language_label(display_translation_language(@meeting, @settings))}
                      </p>
                      <p class="transcript-line mt-2 text-sm leading-7 text-base-content/75 sm:text-base">
                        {translation_for(@meeting, segment.id)}
                      </p>
                    </section>
                  </div>
                </article>
              </div>
            </div>
          </section>

          <aside class="space-y-4 lg:min-h-0 lg:overflow-y-auto lg:pr-1">
            <section
              :if={@meeting.status == "live" && @publisher?}
              class="rounded-box border border-base-300 bg-base-100"
            >
              <div class="border-b border-base-300 px-4 py-3">
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                  Publisher controls
                </p>
                <h2 class="mt-2 text-lg font-semibold tracking-tight text-base-content">
                  Run the live capture
                </h2>
              </div>

              <div
                id="publisher-hook"
                phx-hook="MeetingPublisher"
                data-chunk-duration-ms={@publisher_chunk_duration_ms}
                data-is-publisher={to_string(@publisher?)}
                data-publisher-key={@publisher_key || ""}
                data-client-id={@publisher_client_id}
                data-meeting-id={@meeting.id}
                data-meeting-status={@meeting.status}
                class="space-y-4 p-4"
              >
                <p class="text-sm leading-6 text-base-content/70">{@publisher_message}</p>

                <button
                  id="toggle-capture-button"
                  type="button"
                  data-action="toggle-capture"
                  class="btn btn-neutral w-full justify-center gap-3"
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

                <.form
                  for={@asr_form}
                  id="meeting-asr-form"
                  phx-change="update_asr_language"
                  class="space-y-4"
                >
                  <.input
                    field={@asr_form[:asr_language]}
                    type="select"
                    label="Speech recognition language"
                    options={asr_language_options()}
                    class="select select-bordered w-full"
                  />
                </.form>

                <.button
                  id="finish-meeting-button"
                  phx-click="end_meeting"
                  class="btn btn-outline w-full"
                >
                  Finish meeting
                </.button>

                <div class="rounded-box border border-base-300 bg-base-200/40 px-4 py-4">
                  <div class="flex items-center justify-between gap-3">
                    <div>
                      <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                        Last audio block
                      </p>
                      <h3 class="mt-2 text-sm font-semibold text-base-content">
                        Current send state
                      </h3>
                    </div>
                    <span
                      :if={@publisher_debug_event}
                      class={debug_status_badge(@publisher_debug_event.stage)}
                    >
                      {debug_status_label(@publisher_debug_event.stage)}
                    </span>
                  </div>

                  <p :if={!@publisher_debug_event} class="mt-3 text-sm leading-6 text-base-content/65">
                    No audio block has been processed yet.
                  </p>

                  <div :if={@publisher_debug_event} class="mt-3 space-y-2">
                    <p class="text-sm leading-6 text-base-content/75">
                      {debug_message(@publisher_debug_event)}
                    </p>
                    <p class="text-xs leading-5 text-base-content/55">
                      Block {@publisher_debug_event.chunk_index || "-"} · {format_duration(
                        @publisher_debug_event.duration_ms
                      )} · {format_audio_level(@publisher_debug_event.rms_level)} RMS
                    </p>
                    <p
                      :if={@publisher_debug_event.text}
                      class="font-mono text-xs leading-6 text-base-content/70"
                    >
                      {@publisher_debug_event.text}
                    </p>
                  </div>
                </div>

                <div
                  id="publisher-advanced-tools"
                  phx-update="ignore"
                  class="collapse collapse-arrow rounded-box border border-base-300 bg-base-100"
                >
                  <input type="checkbox" />
                  <div class="collapse-title px-4 py-3 text-sm font-semibold text-base-content">
                    Advanced publisher tools
                  </div>
                  <div class="collapse-content space-y-4 border-t border-base-300 px-4 py-4">
                    <div class="flex items-start justify-between gap-3">
                      <div>
                        <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                          Live tuning
                        </p>
                        <p data-role="tuning-summary" class="mt-2 text-sm text-base-content/65">
                          Boost 1.0x · Gate Normal
                        </p>
                      </div>

                      <button type="button" data-action="reset-tuning" class="btn btn-xs btn-ghost">
                        Reset
                      </button>
                    </div>

                    <label class="space-y-2" for="publisher-boost">
                      <div class="flex items-center justify-between gap-3 text-sm">
                        <span class="font-medium text-base-content">Mic boost</span>
                        <span data-role="boost-value" class="text-base-content/70">1.0x</span>
                      </div>
                      <input
                        id="publisher-boost"
                        data-role="boost-input"
                        type="range"
                        min="1"
                        max="3"
                        step="0.1"
                        value="1"
                        class="range range-sm"
                      />
                      <p class="text-xs leading-5 text-base-content/55">
                        Raise this when speakers are faint. Too much boost will also lift room noise.
                      </p>
                    </label>

                    <label class="space-y-2" for="publisher-gate">
                      <div class="flex items-center justify-between gap-3 text-sm">
                        <span class="font-medium text-base-content">Noise gate</span>
                        <span data-role="gate-value" class="text-base-content/70">Normal</span>
                      </div>
                      <input
                        id="publisher-gate"
                        data-role="gate-input"
                        type="range"
                        min="0"
                        max="100"
                        step="1"
                        value="50"
                        class="range range-sm"
                      />
                      <p class="text-xs leading-5 text-base-content/55">
                        Lower this for quiet voices. Raise it when the room keeps generating ghost words.
                      </p>
                    </label>
                  </div>
                </div>
              </div>
            </section>

            <section
              :if={@meeting.status == "live" && !@publisher?}
              class="rounded-box border border-base-300 bg-base-100"
            >
              <div class="border-b border-base-300 px-4 py-3">
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                  Live meeting
                </p>
                <h2 class="mt-2 text-lg font-semibold tracking-tight text-base-content">
                  Viewer state
                </h2>
              </div>

              <div class="divide-y divide-base-300 px-4">
                <div class="flex items-center justify-between gap-3 py-3 text-sm">
                  <span class="text-base-content/60">Spoken language</span>
                  <span class="font-medium text-base-content">
                    {language_label(@meeting.asr_language)}
                  </span>
                </div>
                <div class="flex items-center justify-between gap-3 py-3 text-sm">
                  <span class="text-base-content/60">Translation target</span>
                  <span class="font-medium text-base-content">
                    {language_label(display_translation_language(@meeting, @settings))}
                  </span>
                </div>
              </div>

              <div class="border-t border-base-300 px-4 py-4">
                <p class="text-sm leading-6 text-base-content/65">
                  Live transcript updates automatically for viewers. The publisher controls start, pause, and finish.
                </p>
              </div>
            </section>

            <section
              :if={@meeting.status == "ended"}
              class="rounded-box border border-base-300 bg-base-100"
            >
              <div class="flex items-center justify-between gap-4 border-b border-base-300 px-4 py-3">
                <div>
                  <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                    Summary
                  </p>
                  <h2 class="mt-2 text-lg font-semibold tracking-tight text-base-content">
                    Whole meeting
                  </h2>
                </div>
                <.button
                  :if={@meeting.status == "ended"}
                  id="request-summary-button"
                  phx-click="request_summary"
                  disabled={@summary_loading}
                  class="btn btn-sm btn-outline"
                >
                  {summary_button_label(@meeting.summaries, @summary_loading)}
                </.button>
              </div>

              <div :if={@meeting.summaries == []} class="p-4">
                <div class="rounded-box border border-dashed border-base-300 px-4 py-4 text-sm leading-6 text-base-content/65">
                  No summary yet. Generate one when you are ready to review the full meeting.
                </div>
              </div>

              <div :if={@meeting.summaries != []} class="space-y-3 p-4">
                <div
                  :for={summary <- Enum.sort_by(@meeting.summaries, &summary_order/1)}
                  class="rounded-box border border-base-300 px-4 py-3"
                >
                  <div class="flex items-center justify-between gap-3">
                    <p class="text-sm font-semibold text-base-content">
                      {summary_language_label(summary.language)}
                    </p>
                    <span class="badge badge-outline border-base-300 text-base-content/60">
                      {summary.mode}
                    </span>
                  </div>
                  <pre class="summary-body mt-3 text-sm leading-6 text-base-content/75">{summary.text}</pre>
                </div>
              </div>
            </section>

            <section
              :if={@meeting.status == "ended"}
              class="rounded-box border border-base-300 bg-base-100"
            >
              <div class="flex items-center justify-between gap-4 border-b border-base-300 px-4 py-3">
                <div>
                  <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                    Replay
                  </p>
                  <h2 class="mt-2 text-lg font-semibold tracking-tight text-base-content">
                    Listen back
                  </h2>
                </div>
                <.link navigate={~p"/settings"} class="btn btn-xs btn-ghost">
                  Voice settings
                </.link>
              </div>

              <div class="space-y-4 p-4">
                <.form
                  for={@replay_form}
                  id="meeting-replay-form"
                  phx-change="update_replay"
                  phx-submit="generate_meeting_tts"
                  class="space-y-4"
                >
                  <.input
                    field={@replay_form[:language]}
                    type="select"
                    label="Language"
                    options={replay_language_options(@settings)}
                    class="select select-bordered w-full"
                  />
                  <.input
                    field={@replay_form[:voice_profile_id]}
                    type="select"
                    label="Voice profile"
                    prompt="Choose a saved voice profile"
                    options={voice_profile_options(@voice_profiles)}
                    class="select select-bordered w-full"
                  />
                  <.button
                    id="generate-replay-button"
                    class="btn btn-primary w-full"
                    disabled={@voice_profiles == []}
                  >
                    Generate replay audio
                  </.button>
                </.form>

                <div
                  :if={@voice_profiles == []}
                  class="rounded-box border border-dashed border-base-300 px-4 py-4 text-sm leading-6 text-base-content/65"
                >
                  Add a voice profile in Settings before generating replay audio.
                </div>

                <div
                  :if={@meeting.tts_artifacts == []}
                  class="rounded-box border border-dashed border-base-300 px-4 py-4 text-sm leading-6 text-base-content/65"
                >
                  Replay clips will appear here after generation.
                </div>

                <div :if={@meeting.tts_artifacts != []} class="space-y-3">
                  <div
                    :for={artifact <- Enum.reverse(@meeting.tts_artifacts)}
                    class="rounded-box border border-base-300 px-4 py-3"
                  >
                    <div class="flex items-center justify-between gap-3">
                      <p class="text-sm font-semibold text-base-content">
                        {tts_label(artifact.source_type)}
                      </p>
                      <span class="badge badge-outline border-base-300 text-base-content/60">
                        {div(artifact.duration_ms, 1000)}s
                      </span>
                    </div>
                    <audio class="mt-4" controls src={artifact.audio_url}></audio>
                  </div>
                </div>
              </div>
            </section>

            <section
              :if={@meeting.status == "ended"}
              class="rounded-box border border-error/30 bg-base-100"
            >
              <div class="border-b border-error/20 px-4 py-3">
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-error/80">
                  Danger zone
                </p>
                <h2 class="mt-2 text-lg font-semibold tracking-tight text-base-content">
                  Delete archived meeting
                </h2>
              </div>

              <div class="space-y-4 p-4">
                <p class="text-sm leading-6 text-base-content/70">
                  This removes the archived meeting, transcript, summaries, and generated replay audio.
                </p>

                <button
                  id="delete-meeting-button"
                  type="button"
                  phx-click="delete_meeting"
                  data-confirm="Delete this archived meeting and all generated assets?"
                  class="btn btn-error btn-outline w-full"
                >
                  Delete meeting
                </button>
              </div>
            </section>
          </aside>
        </main>
      </div>
    </Layouts.app>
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

  defp status_badge("ended"),
    do: "badge badge-outline border-base-300 bg-base-200 text-base-content/65"

  defp status_badge(_status), do: "badge badge-soft badge-primary"

  defp role_badge(true), do: "badge badge-soft badge-success"
  defp role_badge(false), do: "badge badge-outline border-base-300 text-base-content/65"

  defp runtime_badge(true), do: "badge badge-soft badge-success shrink-0 whitespace-nowrap"

  defp runtime_badge(false),
    do: "badge badge-outline border-base-300 text-base-content/60 shrink-0 whitespace-nowrap"

  defp debug_status_label("captured"), do: "Queued"
  defp debug_status_label("error"), do: "Refused"
  defp debug_status_label("ignored"), do: "Refused"
  defp debug_status_label("skipped_silence"), do: "Refused"
  defp debug_status_label("transcribed"), do: "Accepted"
  defp debug_status_label(_stage), do: "Pending"

  defp debug_status_badge("transcribed"), do: "badge badge-soft badge-success"
  defp debug_status_badge("captured"), do: "badge badge-soft badge-info"
  defp debug_status_badge(_stage), do: "badge badge-soft badge-error"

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
