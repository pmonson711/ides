defmodule DemoApp.DbPool do
  use Supervisor

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    children = [
      {DemoApp.DbWorker, []}
    ]

    Supervisor.init(children, strategy: :simple_one_for_one)
  end
end
