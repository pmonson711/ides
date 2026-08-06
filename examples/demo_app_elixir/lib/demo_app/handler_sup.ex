defmodule DemoApp.HandlerSup do
  use Supervisor

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    children = [
      {DemoApp.Auth, []},
      {DemoApp.Api, []},
      {DemoApp.Logger, []}
    ]

    Supervisor.init(children, strategy: :one_for_all, max_restarts: 2, max_seconds: 15)
  end
end
