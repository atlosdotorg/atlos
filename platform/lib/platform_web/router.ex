defmodule PlatformWeb.Router do
  use PlatformWeb, :router

  import PlatformWeb.UserAuth
  import PlatformWeb.APIAuth
  alias PlatformWeb.MountHelperLive

  pipeline :browser do
    plug(RemoteIp)
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_live_flash)
    plug(:put_root_layout, {PlatformWeb.LayoutView, :root})
    plug(:protect_from_forgery)

    plug(:put_secure_browser_headers, %{
      # TODO: There are opportunities to make this content security policy stricter (specifically by adding
      # `default-src 'none'` and removing cdn.jsdelivr.net); this is an opportunity for future improvement. To
      # quote Sobelow, just about any CSP is better than the default (no CSP at all!).
      "content-security-policy" =>
        "object-src 'none'; script-src 'self' api.mapbox.com js.stripe.com hcaptcha.com *.hcaptcha.com unpkg.com static.highlight.io 'unsafe-eval' blob:; base-uri 'none'; worker-src blob: 'self'; child-src blob: 'self' hcaptcha.com *.hcaptcha.com js.stripe.com;"
    })

    plug(:fetch_current_user)
  end

  pipeline :app do
    plug(:put_layout, {PlatformWeb.LayoutView, "interstitial.html"})
  end

  pipeline :interstitial do
    plug(:put_layout, {PlatformWeb.LayoutView, "interstitial.html"})
  end

  pipeline :interstitial_minimal do
    plug(:put_layout, {PlatformWeb.LayoutView, "interstitial_minimal.html"})
  end

  pipeline :api do
    plug(RemoteIp)
    plug(:accepts, ["json"])
  end

  # Enables LiveDashboard only for development
  #
  # If you want to use the LiveDashboard in production, you should put
  # it behind authentication and allow only admins to access it.
  # If your application does not have an admins-only section yet,
  # you can use Plug.BasicAuth to set up some basic authentication
  # as long as you are also using SSL (which you should anyway).
  if Mix.env() in [:dev] do
    import Phoenix.LiveDashboard.Router

    scope "/" do
      pipe_through(:browser)

      live_dashboard("/dashboard",
        metrics: PlatformWeb.Telemetry,
        additional_pages: [
          flame_on: FlameOn.DashboardPage
        ]
      )
    end
  end

  # Enables the Swoosh mailbox preview in development.
  #
  # Note that preview only shows emails that were sent by the same
  # node running the Phoenix server.
  if Mix.env() == :dev do
    scope "/dev" do
      pipe_through(:browser)

      forward("/mailbox", Plug.Swoosh.MailboxPreview)
    end
  end

  scope "/api", PlatformWeb do
    pipe_through([:api, :check_api_token])

    scope "/v1" do
      pipe_through([:require_legacy_token])

      get("/media_versions", APIV1Controller, :media_versions)
      get("/media", APIV1Controller, :media)
    end

    scope "/v2" do
      pipe_through([:require_project_scoped_token])

      get("/source_material", APIV2Controller, :media_versions)
      get("/source_material/:id", APIV2Controller, :media_version)
      post("/source_material/new/:slug", APIV2Controller, :create_media_version)
      post("/incidents/new", APIV2Controller, :create_media)

      post(
        "/source_material/metadata/:id/:namespace",
        APIV2Controller,
        :set_media_version_metadata
      )

      post(
        "/source_material/upload/:id",
        APIV2Controller,
        :upload_media_version_file
      )

      get("/project", APIV2Controller, :project)
      get("/incidents", APIV2Controller, :incidents)
      get("/updates", APIV2Controller, :get_updates)
      post("/add_comment/:slug", APIV2Controller, :add_comment)
      post("/update/:slug/:attribute", APIV2Controller, :update)
    end
  end

  pipeline :require_mcp_enabled do
    plug(PlatformWeb.Plugs.RequireMCPEnabled)
  end

  pipeline :oauth_api do
    plug(RemoteIp)
    plug(PlatformWeb.Plugs.RequireMCPEnabled)
    plug(:accepts, ["json"])
  end

  scope "/.well-known", PlatformWeb do
    pipe_through(:oauth_api)

    get("/oauth-protected-resource", OAuthController, :protected_resource_metadata)
    get("/oauth-protected-resource/mcp", OAuthController, :protected_resource_metadata)
    get("/oauth-authorization-server", OAuthController, :authorization_server_metadata)
  end

  scope "/oauth", PlatformWeb do
    pipe_through(:oauth_api)

    post("/register", OAuthController, :register)
    post("/token", OAuthController, :token)
    post("/revoke", OAuthController, :revoke)
  end

  scope "/oauth", PlatformWeb do
    pipe_through([:browser, :require_mcp_enabled, :require_authenticated_user, :interstitial])

    get("/authorize", OAuthAuthorizeController, :new)
    post("/authorize", OAuthAuthorizeController, :create)
  end

  # Unlike the other APIs, this doesn't check the Accept header: clients ask
  # whether we offer an event stream by requesting one, and expect a 405.
  pipeline :mcp do
    plug(RemoteIp)
    plug(PlatformWeb.Plugs.RequireMCPEnabled)
    plug(:put_format, "json")
    plug(PlatformWeb.MCP.Auth)
  end

  scope "/mcp", PlatformWeb do
    pipe_through(:mcp)

    post("/", MCPController, :handle)
    get("/", MCPController, :reject)
    delete("/", MCPController, :reject)
  end

  scope "/", PlatformWeb do
    get("/health_check", HealthCheckController, :index)
    # Will return non-200 status code after uptime is > 12 hours
    get("/health_check/exp", HealthCheckController, :exp)
  end

  scope "/spi", PlatformWeb do
    pipe_through([:browser, :require_authenticated_user])

    get("/users", SPIController, :user_search)
  end

  scope "/", PlatformWeb do
    pipe_through([:browser, :interstitial])

    get("/users/suspended", UserRegistrationController, :suspended)
    get("/users/no_access", UserRegistrationController, :no_access)
  end

  scope "/", PlatformWeb do
    pipe_through([:browser, :redirect_if_user_is_authenticated, :interstitial])

    get("/users/register", UserRegistrationController, :new)
    post("/users/register", UserRegistrationController, :create)

    get("/users/log_in", UserSessionController, :new)
    post("/users/log_in", UserSessionController, :create)
    get("/users/log_in/mfa", UserSessionController, :new_mfa)
    post("/users/log_in/mfa", UserSessionController, :create_mfa)

    get("/users/reset_password", UserResetPasswordController, :new)
    post("/users/reset_password", UserResetPasswordController, :create)
    get("/users/reset_password/:token", UserResetPasswordController, :edit)
    put("/users/reset_password/:token", UserResetPasswordController, :update)
  end

  scope "/", PlatformWeb do
    pipe_through([:browser, :interstitial])

    delete("/users/log_out", UserSessionController, :delete)
    get("/users/confirm", UserConfirmationController, :new)
    post("/users/confirm", UserConfirmationController, :create)
    get("/users/confirm/:token", UserConfirmationController, :edit)
    post("/users/confirm/:token", UserConfirmationController, :update)
  end

  scope "/", PlatformWeb do
    pipe_through([:browser, :require_authenticated_user, :interstitial_minimal])

    get("/users/onboarding", UserRegistrationController, :onboarding)
  end

  scope "/invite", PlatformWeb do
    pipe_through([:browser, :interstitial_minimal])

    get("/:code", InviteController, :new)
    get("/:code/sign_in_redirect", InviteController, :redirect_to_sign_in)
    post("/:code", InviteController, :accept)
  end

  scope "/", PlatformWeb do
    pipe_through([:browser, :require_authenticated_user, :app])

    # Redirect /map to avoid breaking old links
    get("/map", PageController, :index)
    get("/new", PageController, :new)
    get("/", PageController, :index)

    get("/users/settings", UserSettingsController, :edit)
    put("/users/settings", UserSettingsController, :update)
    get("/users/settings/confirm_email/:token", UserSettingsController, :confirm_email)

    post("/export/incidents", ExportController, :create_csv_export)
    post("/export/full", ExportController, :create_project_full_export)
    post("/export/backup_codes", ExportController, :create_backup_codes_export)

    live_session :default, on_mount: {MountHelperLive, :authenticated} do
      live("/settings", SettingsLive)
      live("/settings/mfa", SettingsLive.MFALive)
      live("/settings/backup_codes", SettingsLive.BackupCodesLive, :backupcode)

      live("/home", HomeLive.Index, :index)

      live("/incidents", MediaLive.Index)

      live("/incidents/:slug", MediaLive.Show, :show)
      live("/incidents/:slug/card", MediaLive.Card)
      live("/incidents/:slug/update/:attribute", MediaLive.Show, :edit)
      live("/incidents/:slug/history/:attribute", MediaLive.Show, :history)
      live("/incidents/:slug/upload", MediaLive.Show, :upload)
      live("/incidents/:slug/upload/merge", MediaLive.Show, :merge)
      live("/incidents/:slug/upload/copy", MediaLive.Show, :copy)
      live("/incidents/:slug/auto_metadata", MediaLive.Show, :auto_metadata)
      live("/incidents/:slug/detail/:scoped_id", MediaLive.Show, :media_version_detail)

      live("/projects", ProjectsLive.Index, :index)
      live("/projects/new", ProjectsLive.Index, :new)
      live("/projects/:id", ProjectsLive.Show, :overview)
      live("/projects/:id/map", ProjectsLive.Show, :map)
      live("/projects/:id/edit", ProjectsLive.Show, :edit)
      live("/projects/:id/access", ProjectsLive.Show, :access)
      live("/projects/:id/deleted", ProjectsLive.Show, :deleted)
      live("/projects/:id/queue", ProjectsLive.Show, :queue)

      live("/profile/:username", ProfilesLive.Show, :show)
      live("/profile/:username/assignments", ProfilesLive.Show, :assignments)
      live("/profile/:username/subscriptions", ProfilesLive.Show, :subscriptions)
      live("/profile/:username/edited", ProfilesLive.Show, :edited)
      live("/profile/:username/admin", ProfilesLive.Show, :admin)
      live("/profile/:username/admin/edit", ProfilesLive.Show, :admin_edit)

      live("/notifications", NotificationsLive)
    end

    live_session :admin, on_mount: {MountHelperLive, :admin} do
      live("/adminland/", AdminlandLive.Index, :activity)
      live("/adminland/users", AdminlandLive.Index, :users)
      live("/adminland/deleted", AdminlandLive.Index, :deleted)
      live("/adminland/activity", AdminlandLive.Index, :activity)
      live("/adminland/announcements", AdminlandLive.Index, :announcements)
      live("/adminland/security", AdminlandLive.Index, :security)
      live("/adminland/security/update", AdminlandLive.Index, :security_mode_create)
      live("/adminland/invites", AdminlandLive.Index, :invites)
      live("/adminland/api", AdminlandLive.Index, :api)
      live("/adminland/api/new", AdminlandLive.Index, :api_new)
    end
  end
end
