# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :platform,
  ecto_repos: [Platform.Repo]

# Postgres' default random_page_cost (4) assumes spinning disks. Combined with the fact that the
# planner doesn't account for detoasting, it makes full-text search on `media` prefer sequential
# scans over the GIN index on `searchable`, which reads the whole table (and its TOAST) per search.
config :platform, Platform.Repo, parameters: [random_page_cost: "1.1"]

# Several containers may start (and migrate) at once. Unlike the default table lock, an advisory lock
# also works for migrations that create indexes concurrently.
config :platform, Platform.Repo, migration_lock: :pg_advisory_lock

# Feature flags
config :platform, :features,
  custom_project_attributes: true,
  project_access_controls: true,
  full_export: true

# Configures the endpoint
config :platform, PlatformWeb.Endpoint,
  url: [host: "localhost"],
  render_errors: [view: PlatformWeb.ErrorView, accepts: ~w(html json), layout: false],
  pubsub_server: Platform.PubSub,
  live_view: [
    signing_salt: "ZesKOiEA",
    # Loading a page leaves a lot of garbage in its process, which is freed once it has been idle for
    # this long
    hibernate_after: 3_000
  ]

# Configures the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :platform, Platform.Mailer, adapter: Swoosh.Adapters.Local

# Swoosh API client is needed for adapters other than SMTP.
config :swoosh, :api_client, Swoosh.ApiClient.Hackney

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.14.0",
  default: [
    args:
      ~w(js/app.js js/map.js js/charts.js --bundle --target=es2017 --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

# Configures Elixir's Logger
config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :remote_ip, :username]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Use Waffle for file uploads
cond do
  not is_nil(System.get_env("S3_BUCKET")) ->
    config :waffle,
      storage: Waffle.Storage.S3,
      bucket: {:system, "S3_BUCKET"},
      virtual_host: true,
      # milliseconds
      version_timeout: 120_000

  # Perhaps we'll support other storage backends in the future...

  true ->
    config :waffle,
      storage: Waffle.Storage.Local,
      asset_host: "http://localhost:#{System.get_env("PORT", "4000")}/"
end

config :ex_aws,
  access_key_id: {:system, "AWS_ACCESS_KEY_ID"},
  secret_access_key: {:system, "AWS_SECRET_ACCESS_KEY"},
  region: {:system, "AWS_REGION"},
  s3: [
    region: {:system, "AWS_REGION"}
  ]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"

import_config "appsignal.exs"

config :platform, Oban,
  repo: Platform.Repo,
  plugins: [
    Oban.Plugins.Pruner,
    {Oban.Plugins.Cron,
     crontab: [
       {"0 * * * *", Platform.Workers.Custodian},
       {"*/5 * * * *", Platform.Workers.ExportWorker, args: %{clean_up: true}}
     ]}
  ],
  # We only want one instance of ffmpeg running on the server at a time...
  # Exports are bound by the network and the database
  queues: [
    csv_exports: 2,
    full_exports: 1,
    media_archival: 1,
    auto_metadata: 1,
    custodian: 1,
    duplicate_detection: 3
  ]
