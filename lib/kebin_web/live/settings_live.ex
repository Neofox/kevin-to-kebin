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
    <Layouts.app flash={@flash}>
      <div class="mx-auto flex min-h-screen max-w-5xl flex-col gap-6 px-4 py-4 sm:px-6 lg:px-8">
        <header class="flex flex-wrap items-start justify-between gap-4 border-b border-base-300 pb-4">
          <div>
            <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
              Settings
            </p>
            <h1 class="mt-2 text-3xl font-semibold tracking-tight text-base-content sm:text-4xl">
              Shared meeting defaults
            </h1>
            <p class="mt-2 max-w-2xl text-sm leading-6 text-base-content/70 sm:text-base">
              Manage the default translation target and the voice profiles used for replay generation.
            </p>
          </div>

          <.link navigate={~p"/"} class="btn btn-sm btn-outline">
            <.icon name="hero-arrow-left" class="size-4" /> Back to meetings
          </.link>
        </header>

        <main class="grid gap-6 lg:grid-cols-[minmax(0,18rem)_minmax(0,1fr)]">
          <section class="rounded-box border border-base-300 bg-base-100 p-5">
            <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
              Translation
            </p>
            <h2 class="mt-2 text-xl font-semibold tracking-tight text-base-content">
              Default target language
            </h2>

            <.form
              for={@settings_form}
              id="settings-form"
              phx-submit="save_settings"
              class="mt-5 space-y-4"
            >
              <.input
                field={@settings_form[:preferred_translation_language]}
                type="select"
                label="Translate meetings into"
                options={[
                  {"Korean", "ko"},
                  {"Japanese", "ja"},
                  {"Chinese", "zh"}
                ]}
                class="select select-bordered w-full"
              />
              <.button id="save-settings-button" class="btn btn-primary w-full">
                Save default language
              </.button>
            </.form>
          </section>

          <section class="rounded-box border border-base-300 bg-base-100">
            <div class="flex items-center justify-between gap-4 border-b border-base-300 px-5 py-4">
              <div>
                <p class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55">
                  Voice profiles
                </p>
                <h2 class="mt-2 text-xl font-semibold tracking-tight text-base-content">
                  Replay voice library
                </h2>
              </div>
              <span class="text-sm text-base-content/55">{Enum.count(@voice_profiles)} saved</span>
            </div>

            <div class="grid gap-6 p-5 lg:grid-cols-[minmax(0,0.9fr)_minmax(0,1.1fr)]">
              <.form
                for={@voice_form}
                id="voice-profile-form"
                phx-change="validate_voice_profile"
                phx-submit="save_voice_profile"
                class="space-y-4"
              >
                <.input
                  field={@voice_form[:name]}
                  label="Name"
                  placeholder="Team lead"
                  class="input input-bordered w-full"
                />
                <.input
                  field={@voice_form[:reference_text]}
                  type="textarea"
                  label="Reference text"
                  placeholder="Paste the transcript for the reference audio."
                  class="textarea textarea-bordered min-h-40 w-full"
                />
                <div class="space-y-2">
                  <label
                    class="text-xs font-semibold uppercase tracking-[0.16em] text-base-content/55"
                    for="voice-sample"
                  >
                    Reference audio
                  </label>
                  <.live_file_input
                    id="voice-sample"
                    upload={@uploads.voice_sample}
                    class="file-input file-input-bordered w-full"
                  />
                </div>
                <.button id="save-voice-profile-button" class="btn btn-primary w-full">
                  Save voice profile
                </.button>
              </.form>

              <div class="space-y-3">
                <div
                  :if={@voice_profiles == []}
                  class="rounded-box border border-dashed border-base-300 px-4 py-4 text-sm leading-6 text-base-content/65"
                >
                  No saved voice profiles yet. Add one here so archived meetings can generate replay audio.
                </div>

                <div
                  :for={profile <- @voice_profiles}
                  class="rounded-box border border-base-300 px-4 py-4"
                >
                  <div class="flex items-start justify-between gap-3">
                    <div>
                      <p class="text-sm font-semibold text-base-content">{profile.name}</p>
                      <p class="mt-1 text-xs text-base-content/55">{profile.original_file_name}</p>
                    </div>
                    <span class="font-mono text-xs text-base-content/50">{profile.id}</span>
                  </div>
                  <p :if={profile.reference_text} class="mt-3 text-sm leading-6 text-base-content/70">
                    {profile.reference_text}
                  </p>
                </div>
              </div>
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

  defp blank_to_fallback(nil, fallback), do: fallback
  defp blank_to_fallback("", fallback), do: fallback
  defp blank_to_fallback(value, _fallback), do: String.trim(value)
end
