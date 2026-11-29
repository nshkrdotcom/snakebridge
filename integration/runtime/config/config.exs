import Config

# grpc-elixir 1.1 exposes its receive limit globally. This value bounds the
# protobuf message, leaving five bytes for the gRPC prefix in the 8 MiB frame.
# The frame's JSON body is smaller again by its protobuf field overhead.
config :grpc, max_message_length: 8_388_603, pool_enabled: false
