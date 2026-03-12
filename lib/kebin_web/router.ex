defmodule KebinWeb.Router do
  use KebinWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {KebinWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", KebinWeb do
    pipe_through :browser

    live "/", HomeLive, :index
    live "/settings", SettingsLive, :index
    live "/meets/:id", MeetingLive, :show
  end

  scope "/api", KebinWeb do
    pipe_through :api

    get "/meets", MeetingApiController, :index
    post "/meets", MeetingApiController, :create
    get "/meets/:id", MeetingApiController, :show
    post "/meets/:id/summaries", MeetingApiController, :summaries
    post "/meets/:id/tts", MeetingApiController, :tts
    post "/meets/:id/end", MeetingApiController, :end_meeting
    get "/voice_profiles", VoiceProfileApiController, :index
    post "/voice_profiles", VoiceProfileApiController, :create
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:kebin, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: KebinWeb.Telemetry
    end
  end
end
