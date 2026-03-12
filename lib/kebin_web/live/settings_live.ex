defmodule KebinWeb.SettingsLive do
  use KebinWeb, :live_view

  alias Kebin.Meetings
  alias Kebin.Meetings.Store

  @impl true
  def mount(_params, _session, socket) do
    settings = Meetings.get_settings()
    voice_profiles = Meetings.list_voice_profiles()

    socket =
      socket
      |> assign(
        page_title: "Settings",
        settings: settings,
        voice_profiles: voice_profiles,
        settings_form:
          to_form(%{"preferred_translation_language" => settings.preferred_translation_language},
            as: :settings
          ),
        voice_form: to_form(%{"name" => "", "reference_text" => ""}, as: :voice_profile)
      )
      |> allow_upload(:voice_sample,
        accept: ~w(.wav .mp3 .m4a .aac .webm),
        max_entries: 1,
        max_file_size: 30_000_000
      )

    if connected?(socket) do
      Meetings.subscribe_settings()
      Meetings.subscribe_voice_profiles()
    end

    {:ok, socket}
  end

  @impl true
  def handle_event("save_settings", %{"settings" => params}, socket) do
    settings =
      Meetings.update_settings(%{
        preferred_translation_language: params["preferred_translation_language"]
      })

    {:noreply,
     socket
     |> assign(:settings, settings)
     |> assign(
       :settings_form,
       to_form(%{"preferred_translation_language" => settings.preferred_translation_language},
         as: :settings
       )
     )
     |> put_flash(:info, "Settings saved.")}
  end

  def handle_event("validate_voice_profile", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("save_voice_profile", %{"voice_profile" => params}, socket) do
    uploaded =
      consume_uploaded_entries(socket, :voice_sample, fn %{path: path}, entry ->
        stored_file_name = Store.persist_upload(path, entry.client_name)

        profile =
          Meetings.create_voice_profile(%{
            name: blank_to_fallback(params["name"], "Voice profile"),
            reference_text: blank_to_nil(params["reference_text"]),
            original_file_name: entry.client_name,
            stored_file_name: stored_file_name
          })

        {:ok, profile}
      end)

    case uploaded do
      [_profile | _rest] ->
        {:noreply,
         socket
         |> assign(
           :voice_form,
           to_form(%{"name" => "", "reference_text" => ""}, as: :voice_profile)
         )
         |> put_flash(:info, "Voice profile saved.")}

      [] ->
        {:noreply, put_flash(socket, :error, "Select a reference audio file before saving.")}
    end
  end

  @impl true
  def handle_info({:settings_updated, settings}, socket) do
    {:noreply,
     socket
     |> assign(:settings, settings)
     |> assign(
       :settings_form,
       to_form(%{"preferred_translation_language" => settings.preferred_translation_language},
         as: :settings
       )
     )}
  end

  def handle_info({:voice_profiles_updated, voice_profiles}, socket) do
    {:noreply, assign(socket, :voice_profiles, voice_profiles)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="meeting-shell min-h-screen px-4 py-6 sm:px-6 lg:px-10">
      <Layouts.flash_group flash={@flash} />
      <main class="mx-auto flex max-w-6xl flex-col gap-6">
        <section class="paper-panel rounded-[2.2rem] px-6 py-6 lg:px-8">
          <div class="flex flex-col gap-4 md:flex-row md:items-end md:justify-between">
            <div>
              <.link navigate={~p"/"} class="eyebrow-link">Lobby</.link>
              <h1 class="display-title mt-3">Settings</h1>
              <p class="mt-3 max-w-3xl text-sm leading-7 text-stone-700">
                Global server settings are shared by all users. Choose the preferred translation language and manage cloned voice reference profiles here.
              </p>
            </div>
          </div>
        </section>

        <section class="grid gap-6 lg:grid-cols-[0.9fr_1.1fr]">
          <section class="paper-panel rounded-[2.2rem] px-6 py-6 lg:px-8">
            <p class="section-kicker">Translation</p>
            <h2 class="section-title">Preferred target language</h2>
            <.form for={@settings_form} phx-submit="save_settings" class="mt-5 space-y-4">
              <.input
                field={@settings_form[:preferred_translation_language]}
                type="select"
                label="Translate meetings into"
                options={[
                  {"Korean", "ko"},
                  {"Japanese", "ja"},
                  {"Chinese", "zh"}
                ]}
                class="select select-bordered w-full bg-white"
              />
              <.button class="btn w-full bg-stone-900 text-white hover:bg-stone-700">
                Save Settings
              </.button>
            </.form>
          </section>

          <section class="paper-panel rounded-[2.2rem] px-6 py-6 lg:px-8">
            <p class="section-kicker">Voice profiles</p>
            <h2 class="section-title">Shared cloned playback references</h2>

            <.form
              for={@voice_form}
              phx-change="validate_voice_profile"
              phx-submit="save_voice_profile"
              class="mt-5 space-y-4"
            >
              <.input
                field={@voice_form[:name]}
                label="Name"
                placeholder="Team leader"
                class="input input-bordered w-full bg-white"
              />
              <.input
                field={@voice_form[:reference_text]}
                type="textarea"
                label="Reference text"
                placeholder="Paste the transcript for the reference audio."
                class="textarea textarea-bordered min-h-28 w-full bg-white"
              />
              <div class="space-y-2">
                <label class="text-sm font-semibold text-stone-700">Reference audio</label>
                <.live_file_input
                  upload={@uploads.voice_sample}
                  class="file-input file-input-bordered w-full bg-white"
                />
              </div>
              <.button class="btn w-full border-none bg-[var(--ember)] text-white hover:bg-[var(--oxide)]">
                Save Voice Profile
              </.button>
            </.form>

            <div class="mt-6 space-y-3">
              <div :for={profile <- @voice_profiles} class="voice-card">
                <div class="flex items-center justify-between gap-3">
                  <p class="font-semibold text-stone-900">{profile.name}</p>
                  <span class="font-mono text-xs text-stone-500">{profile.id}</span>
                </div>
                <p class="mt-2 text-xs uppercase tracking-[0.22em] text-stone-500">
                  {profile.original_file_name}
                </p>
                <p :if={profile.reference_text} class="mt-3 text-sm leading-6 text-stone-700">
                  {profile.reference_text}
                </p>
              </div>

              <div :if={@voice_profiles == []} class="empty-card">
                No saved voice profiles yet.
              </div>
            </div>
          </section>
        </section>
      </main>
    </div>
    """
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: String.trim(value)

  defp blank_to_fallback(nil, fallback), do: fallback
  defp blank_to_fallback("", fallback), do: fallback
  defp blank_to_fallback(value, _fallback), do: String.trim(value)
end
