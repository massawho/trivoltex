defmodule TrivoltexWeb.Router do
  use TrivoltexWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug TrivoltexWeb.Locale
    plug :fetch_live_flash
    plug :put_root_layout, html: {TrivoltexWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :export do
    plug :accepts, ["html", "csv"]
    plug :fetch_session
    plug TrivoltexWeb.Locale
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/exports", TrivoltexWeb do
    pipe_through :export

    get "/readings.csv", ExportController, :readings
  end

  scope "/", TrivoltexWeb do
    pipe_through :browser

    post "/locale/:locale", LocaleController, :update

    live_session :default, on_mount: [TrivoltexWeb.Locale] do
      live "/", OverviewLive, :index
      live "/telemetry", DashboardLive, :index
      live "/settings", SettingsLive, :index

      live "/devices", DeviceLive.Index, :index
      live "/devices/new", DeviceLive.Form, :new
      live "/devices/:id", DeviceLive.Show, :show
      live "/devices/:id/edit", DeviceLive.Form, :edit
    end
  end

  scope "/api/v1", TrivoltexWeb do
    pipe_through :api
    resources "/readings", ReadingController, only: [:create]
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:trivoltex, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: TrivoltexWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
