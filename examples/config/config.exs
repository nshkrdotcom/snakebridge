import Config

if config_env() in [:agent, :agent_fault] do
  config :sub, native: :none
end

# Compile the original-owner receive cut only for the explicit qualification
# invocation. Ordinary example and package builds omit the test callback.
if config_env() == :agent_fault do
  config :sub_ind_core, transport_reply_loss_test_hook: true
end
