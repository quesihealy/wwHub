import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :ww_hub, WwHubWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "X3YetnaZtF4Ra2fglhq/wlt3j1afdqMr5f11gJrlAJXHYinBwlze7f5xHX1TcxnA",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Don't hit Dreamflows or Open-Meteo from tests.
config :ww_hub, WwHub.Conditions, auto_refresh: false
