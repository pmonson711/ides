defmodule DemoApp do
  use Supervisor

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    children = [
      {DemoApp.DbPool, []},
      {DemoApp.WebSup, []},
      %{id: :cache, start: {DemoApp.Cache, :start_link, []}, restart: :permanent, type: :worker}
    ]

    Supervisor.init(children, strategy: :one_for_one, max_restarts: 3, max_seconds: 10)
  end
end
