defmodule Platform.CacheSweeper do
  @moduledoc """
  Periodically removes expired `defmemo` results.

  Memoize only discards an expired result when the same function is called again with the same
  arguments. Results for arguments that don't recur (e.g., a search query) would otherwise stay in
  memory until the application restarts.
  """
  use GenServer

  @interval_ms 15_000

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  def init(opts) do
    {:ok, schedule(Keyword.get(opts, :interval, @interval_ms))}
  end

  @impl true
  def handle_info(:sweep, interval) do
    Memoize.garbage_collect()
    {:noreply, schedule(interval)}
  end

  defp schedule(interval) do
    Process.send_after(self(), :sweep, interval)
    interval
  end
end
