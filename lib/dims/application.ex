defmodule Dims.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [Dims.Cache]
    Supervisor.start_link(children, strategy: :one_for_one, name: Dims.Supervisor)
  end
end
