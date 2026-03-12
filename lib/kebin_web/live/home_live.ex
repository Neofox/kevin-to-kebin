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
    <div class="meeting-shell min-h-screen px-4 py-6 sm:px-6 lg:px-10">
      <Layouts.flash_group flash={@flash} />
      <main class="mx-auto flex max-w-7xl flex-col gap-6">
        <section class="hero-slab">
          <div class="space-y-5">
            <div class="flex flex-wrap gap-4">
              <p class="eyebrow-link">Local meeting interpreter</p>
              <.link navigate={~p"/settings"} class="eyebrow-link">Settings</.link>
            </div>
            <h1 class="display-title max-w-4xl">
              One publisher, many viewers, zero auth screens.
            </h1>
            <p class="max-w-2xl text-base leading-7 text-stone-700 sm:text-lg">
              Start a room, copy the meet ID, and keep everyone synced with live English transcription, Korean translation, archived summaries, and local replay.
            </p>
          </div>

          <div class="grid gap-4 lg:grid-cols-2">
            <div class="paper-panel rounded-[2rem] px-5 py-5">
              <p class="section-kicker">Create a new meet</p>
              <.form for={@create_form} phx-submit="create" class="mt-4 space-y-4">
                <.input
                  field={@create_form[:title]}
                  label="Meeting title"
                  placeholder="Weekly sync, architecture review, daily standup"
                  class="input input-bordered w-full bg-white"
                />
                <.input
                  field={@create_form[:asr_language]}
                  type="select"
                  label="Spoken language"
                  options={asr_language_options()}
                  class="select select-bordered w-full bg-white"
                />
                <.button class="btn w-full border-none bg-stone-950 text-white hover:bg-stone-800">
                  Create and become publisher
                </.button>
              </.form>
            </div>

            <div class="paper-panel rounded-[2rem] px-5 py-5">
              <p class="section-kicker">Join an existing meet</p>
              <.form for={@join_form} phx-submit="join" class="mt-4 space-y-4">
                <.input
                  field={@join_form[:id]}
                  label="Meet ID"
                  placeholder="Paste the ID shared by the publisher"
                  class="input input-bordered w-full bg-white"
                />
                <.button class="btn w-full border-none bg-[var(--ember)] text-white hover:bg-[var(--oxide)]">
                  Join as viewer
                </.button>
              </.form>
            </div>
          </div>
        </section>

        <section class="paper-panel rounded-[2.2rem] px-6 py-6 lg:px-8">
          <div class="flex items-end justify-between gap-4">
            <div>
              <p class="section-kicker">History</p>
              <h2 class="section-title">Previous meets</h2>
            </div>
            <p class="text-sm uppercase tracking-[0.22em] text-stone-500">
              {Enum.count(@meetings)} stored
            </p>
          </div>

          <div class="mt-6 grid gap-4 md:grid-cols-2 xl:grid-cols-3">
            <.link
              :for={meeting <- @meetings}
              navigate={~p"/meets/#{meeting.id}"}
              class="history-card"
            >
              <div class="flex items-center justify-between gap-3">
                <p class="font-mono text-sm font-semibold text-stone-700">{meeting.id}</p>
                <span class={status_badge(meeting.status)}>
                  {if meeting.status == "ended", do: "archived", else: "ongoing"}
                </span>
              </div>
              <h3 class="mt-4 text-xl font-semibold leading-tight text-stone-900">{meeting.title}</h3>
              <p class="mt-2 text-sm leading-6 text-stone-600">
                {meeting.transcript_count} segments · {meeting.summary_count} summaries
              </p>
              <p class="mt-4 text-xs uppercase tracking-[0.22em] text-stone-500">
                Updated {format_time(meeting.updated_at)}
              </p>
            </.link>

            <div :if={@meetings == []} class="empty-card">
              No meetings yet. Create one above to open the first room.
            </div>
          </div>
        </section>
      </main>
    </div>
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

  defp status_badge("ended"), do: "status-badge archived"
  defp status_badge(_status), do: "status-badge live"

  defp asr_language_options do
    Meetings.Model.asr_languages()
    |> Enum.map(&{language_label(&1), &1})
  end

  defp language_label("ko"), do: "Korean"
  defp language_label(_language), do: "English"
end
