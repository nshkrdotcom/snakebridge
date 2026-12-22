Code.require_file("paths.exs", __DIR__)

if Application.get_env(:markdown_examples, :custody),
  do: Code.require_file("custody.exs", __DIR__)

Code.require_file("render.ex", __DIR__)
[_ | _] = cases = System.argv()
Render.main(cases)
