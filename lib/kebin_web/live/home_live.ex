defmodule KebinWeb.HomeLive do
  use KebinWeb, :live_view

  alias Kebin.Meetings

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Meetings.subscribe_history()

    {:ok,
     assign(socket,
       page_title: "Kebin Local Meeting Interpreter",
       meetings: Meetings.list_meetings(),
       create_form: to_form(%{"title" => "", "asr_language" => "en"}, as: :meeting),
       join_form: to_form(%{"id" => ""}, as: :join)
     )}
  end

  @impl true
  def handle_event("create", %{"meeting" => params}, socket) do
    meeting =
      Meetings.create_meeting(%{
        title: blank_to_nil(params["title"]),
        asr_language: params["asr_language"]
      })

    {:noreply,
     socket
     |> put_flash(:info, "Meeting #{meeting.id} created.")
     |> push_navigate(to: ~p"/meets/#{meeting.id}?publisher_key=#{meeting.publisher_key}")}
  end

  def handle_event("join", %{"join" => %{"id" => id}}, socket) do
    {:noreply, push_navigate(socket, to: ~p"/meets/#{String.trim(id)}")}
  end

  @impl true
  def handle_info({:history_updated, meetings}, socket) do
    {:noreply, assign(socket, :meetings, meetings)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="mx-auto flex min-h-screen max-w-6xl flex-col gap-6 px-4 py-4 sm:px-6 lg:px-8">
        <header class="flex flex-wrap items-start justify-between gap-4 border-b border-base-300 pb-4">
          <div>
            <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
              Kebin workspace
            </p>
            <h1 class="mt-2 text-3xl font-semibold tracking-tight text-base-content sm:text-4xl">
              Meetings
            </h1>
            <p class="mt-2 max-w-2xl text-sm leading-6 text-base-content/70 sm:text-base">
              Create a room, join an active one, and get to the live transcript quickly.
            </p>
          </div>

          <.link navigate={~p"/settings"} class="btn btn-sm btn-outline">
            <.icon name="hero-cog-6-tooth" class="size-4" /> Settings
          </.link>
        </header>

        <main class="grid gap-6 lg:grid-cols-[minmax(0,24rem)_minmax(0,1fr)]">
          <section class="rounded-box border border-base-300 bg-base-100">
            <div class="flex flex-col divide-y divide-base-300">
              <section class="p-5">
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                  Create meeting
                </p>
                <h2 class="mt-2 text-xl font-semibold tracking-tight text-base-content">
                  Start as publisher
                </h2>
                <p class="mt-2 text-sm leading-6 text-base-content/70">
                  Open a room, share the meeting ID, and begin local transcription when the conversation starts.
                </p>

                <.form
                  for={@create_form}
                  id="create-meeting-form"
                  phx-submit="create"
                  class="mt-5 space-y-4"
                >
                  <.input
                    field={@create_form[:title]}
                    label="Meeting title"
                    placeholder="Weekly sync, architecture review, daily standup"
                    class="input input-bordered w-full"
                  />
                  <.input
                    field={@create_form[:asr_language]}
                    type="select"
                    label="Spoken language"
                    options={asr_language_options()}
                    class="select select-bordered w-full"
                  />
                  <.button id="create-meeting-button" class="btn btn-primary w-full">
                    Create meeting
                  </.button>
                </.form>
              </section>

              <section class="p-5">
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                  Join meeting
                </p>
                <h2 class="mt-2 text-xl font-semibold tracking-tight text-base-content">
                  Open as viewer
                </h2>
                <p class="mt-2 text-sm leading-6 text-base-content/70">
                  Paste the meeting ID from the publisher to jump straight to the live transcript.
                </p>

                <.form
                  for={@join_form}
                  id="join-meeting-form"
                  phx-submit="join"
                  class="mt-5 space-y-4"
                >
                  <.input
                    field={@join_form[:id]}
                    label="Meeting ID"
                    placeholder="Paste the shared ID"
                    class="input input-bordered w-full"
                  />
                  <.button id="join-meeting-button" class="btn btn-outline w-full">
                    Join meeting
                  </.button>
                </.form>
              </section>
            </div>
          </section>

          <section class="rounded-box border border-base-300 bg-base-100">
            <div class="flex items-center justify-between gap-4 border-b border-base-300 px-5 py-4">
              <div>
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                  Recent meetings
                </p>
                <h2 class="mt-2 text-xl font-semibold tracking-tight text-base-content">
                  Open an existing room
                </h2>
              </div>
              <span class="text-sm text-base-content/55">{Enum.count(@meetings)} stored</span>
            </div>

            <div :if={@meetings == []} class="p-5">
              <div class="rounded-box border border-dashed border-base-300 px-4 py-4 text-sm leading-6 text-base-content/65">
                No meetings yet. Create one above to open the first room.
              </div>
            </div>

            <div :if={@meetings != []} class="divide-y divide-base-300">
              <.link
                :for={meeting <- @meetings}
                navigate={~p"/meets/#{meeting.id}"}
                class="grid gap-3 px-5 py-4 transition-colors hover:bg-base-200/60 sm:grid-cols-[minmax(0,1fr)_auto]"
              >
                <div>
                  <div class="flex flex-wrap items-center gap-2">
                    <span class={status_badge(meeting.status)}>
                      {if meeting.status == "ended", do: "Archived", else: "Ongoing"}
                    </span>
                    <span class="font-mono text-xs text-base-content/55">{meeting.id}</span>
                  </div>
                  <h3 class="mt-3 text-sm font-semibold text-base-content sm:text-base">
                    {meeting.title}
                  </h3>
                  <p class="mt-1 text-xs text-base-content/55 sm:text-sm">
                    Updated {format_time(meeting.updated_at)}
                  </p>
                </div>

                <div class="text-left text-xs leading-5 text-base-content/60 sm:text-right sm:text-sm">
                  <p>{meeting.transcript_count} transcript segments</p>
                  <p>{meeting.summary_count} summaries</p>
                </div>
              </.link>
            </div>
          </section>
        </main>
      </div>
    </Layouts.app>
    """
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: String.trim(value)

  defp format_time(timestamp) do
    case DateTime.from_iso8601(timestamp) do
      {:ok, datetime, _offset} -> Calendar.strftime(datetime, "%Y-%m-%d %H:%M")
      _ -> timestamp
    end
  end

  defp status_badge("ended"),
    do: "badge badge-outline border-base-300 bg-base-200 text-base-content/65"

  defp status_badge(_status), do: "badge badge-soft badge-primary"

  defp asr_language_options do
    Meetings.Model.asr_languages()
    |> Enum.map(&{language_label(&1), &1})
  end

  defp language_label("ko"), do: "Korean"
  defp language_label(_language), do: "English"
end
