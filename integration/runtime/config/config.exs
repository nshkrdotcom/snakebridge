import Config

# grpc-elixir 1.1 exposes its receive limit globally. This value bounds the
# protobuf message, leaving five bytes for the gRPC prefix in the 8 MiB frame.
# The frame's JSON body is smaller again by its protobuf field overhead.
config :grpc, max_message_length: 8_388_603, pool_enabled: false

# Only an isolated explicit remote/owned fixture copy supplies this file.
if File.regular?(Path.join(__DIR__, "local.exs")), do: import_config("local.exs")
