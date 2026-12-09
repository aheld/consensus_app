# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :consensus, :scopes,
  user: [
    default: true,
    module: Consensus.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :id,
    schema_table: :users,
    test_data_fixture: Consensus.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :consensus,
  ecto_repos: [Consensus.Repo],
  generators: [timestamp_type: :utc_datetime]

# The name of the signed cookie that carries an accountless organizer's token
# (`ConsensusWeb.OrganizerAuth`, D-058). Its own cookie rather than a key in the
# Phoenix session, because the session cookie has no max_age and dies when the
# browser quits. Production overrides it with a `__Host-` name in config/prod.exs.
config :consensus, :organizer_cookie, "_consensus_organizer"

# Configure the endpoint
config :consensus, ConsensusWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  # `root_layout` rather than the generator's `layout: false`: `ConsensusWeb.ErrorHTML`'s
  # 404 and 500 templates render the global chrome (D-041), and without the root layout
  # they would come back as a bare fragment with no `<head>` — and so no stylesheet.
  render_errors: [
    formats: [html: ConsensusWeb.ErrorHTML, json: ConsensusWeb.ErrorJSON],
    root_layout: {ConsensusWeb.Layouts, :root},
    layout: false
  ],
  pubsub_server: Consensus.PubSub,
  live_view: [signing_salt: "15BUGAY7"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :consensus, Consensus.Mailer, adapter: Swoosh.Adapters.Local

# Consensus.LinkPreview fetches OpenGraph/HTML metadata for a pasted URL through this
# module (config/test.exs points it at a stub instead). cache_ttl_ms / cache_error_ttl_ms
# are read by Consensus.LinkPreview.Cache and default to 6 hours / 5 minutes when unset.
config :consensus, Consensus.LinkPreview, fetcher: Consensus.LinkPreview.Fetcher.Req

# Consensus.Compose (describe-to-create) reaches Gemini through this client
# (config/test.exs swaps in a stub). `model` is the one knob — a `-latest` alias so
# it tracks current Flash, overridable at runtime via GEMINI_MODEL (config/runtime.exs);
# swapping providers is a one-line client change. `api_key` is injected from the
# GEMINI_API_KEY env var in any non-test environment (prod secret, or a dev var for a
# live `mix phx.server`); test leaves it to the stub. With no key `suggest/1` runs its
# deterministic fallback rather than failing (D-039 shape — see config/runtime.exs).
config :consensus, Consensus.Compose,
  client: Consensus.Compose.Client.Gemini,
  endpoint: "https://generativelanguage.googleapis.com/v1beta",
  model: "gemini-flash-latest",
  request_timeout_ms: 8_000

# The Consensus.Discovery provider registry: activity type => {adapter, opts}, read
# with Map.get/3 and never branched on (CLAUDE.md product invariant 2; the shape is
# docs/research/activity-discovery.md §4.4). Four types resolve to the SAME module
# with different category data — the invariant-12 proof: there is no per-type code
# for a branch to live in. `categories:` is an allowlist over Nominatim's answer
# (its `category`/`type` pair), not a query filter: free-text search cannot be
# filtered by tag, so ten results come back and the ones outside the list are
# dropped (D-059). `category_tag:` names the extratag an option's generic `category`
# detail is read from (without one, Nominatim's own `type`), and `category_label:` is
# what the UI calls that field — data, so "Cuisine" is never a branch (D-060). Each
# entry is an ORDERED LIST (D-060 §3.4): the shared catalog answers first and the first
# non-empty answer wins, so a catalog hit sends no Nominatim request; the type reaches
# the catalog as data (`activity_type:`), because no adapter is ever told it. An
# unregistered type falls through to {:ok, []} and the
# typed/paste path. config/test.exs replaces this map with a stub registry, so the
# live adapter is never reached from the suite; config/runtime.exs repeats it for
# ASSIST_LIVE=1, and test/consensus/discovery/provider/nominatim_test.exs asserts the
# two copies agree.
config :consensus, Consensus.Discovery,
  providers: %{
    "restaurant" => [
      {Consensus.Catalog.Provider, activity_type: "restaurant"},
      {Consensus.Discovery.Provider.Nominatim,
       categories: [
         {"amenity", "restaurant"},
         {"amenity", "fast_food"},
         {"amenity", "cafe"},
         {"amenity", "pub"},
         {"amenity", "food_court"},
         {"amenity", "biergarten"}
       ],
       category_tag: "cuisine",
       category_label: "Cuisine"}
    ],
    "bar" => [
      {Consensus.Catalog.Provider, activity_type: "bar"},
      {Consensus.Discovery.Provider.Nominatim,
       categories: [
         {"amenity", "bar"},
         {"amenity", "pub"},
         {"amenity", "biergarten"},
         {"amenity", "nightclub"}
       ]}
    ],
    "bowling" => [
      {Consensus.Catalog.Provider, activity_type: "bowling"},
      {Consensus.Discovery.Provider.Nominatim, categories: [{"leisure", "bowling_alley"}]}
    ],
    "cinema" => [
      {Consensus.Catalog.Provider, activity_type: "cinema"},
      {Consensus.Discovery.Provider.Nominatim, categories: [{"amenity", "cinema"}]}
    ]
  }

# The one Nominatim client's HTTP seam, shared by the geocoder and the POI provider
# (config/test.exs points it at a stub instead).
config :consensus, Consensus.Discovery.Nominatim, http: Consensus.Discovery.Nominatim.HTTP.Req

# The area geocode is restricted to these countries (a comma-separated ISO 3166-1
# list, or nil for none). Without it a bare ZIP is a global question: "19125", a
# Philadelphia ZIP, resolves to La Spezia, Italy. One deployment for one circle of
# friends; widening it ("us,ca") is a config change. docs/plans/nominatim-lookup.md §1.8.
config :consensus, Consensus.Discovery.Geocoder, countrycodes: "us"

# The IANA time zone database behind `DateTime.new/4` and `DateTime.shift_zone/2`, which
# `Consensus.Deadlines` needs to turn an organizer's wall-clock deadline into a real
# instant (D-055). Elixir's default is `Calendar.UTCOnlyTimeZoneDatabase`, which answers
# `{:error, :utc_only_time_zone_database}` for every named zone.
#
# `:tz` compiles the database in at BUILD time. Its updater processes
# (`Tz.UpdatePeriodically`, `Tz.WatchPeriodically`) are deliberately NOT in
# `Consensus.Application`'s supervision tree: D-031 rejected a zone database over "a
# runtime data download, a periodic updater, and a new failure mode at boot", and all
# three of those objections are about the updater, not the data. The data goes stale
# between deploys and refreshes on the next one — accepted, and the honest cost of not
# running an updater. See docs/plans/custom-deadline.md §3.
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  consensus: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.0",
  consensus: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :cid]

# The Assisted Add's lookup chain, rendered by Consensus.Discovery.Telemetry.
# `level: nil` attaches no handler at all; anything else is the level its lines
# are logged at. The venue query and the typed area ARE logged — see that
# module's moduledoc for why that is a deliberate call and not an oversight.
config :consensus, Consensus.Discovery.Telemetry, level: :info

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
