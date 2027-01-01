import Config

if config_env() == :agent do
  config :sub, native: :none
end
