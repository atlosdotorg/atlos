defmodule PlatformWeb.ReleaseMemory do
  @moduledoc """
  Frees the memory that is left over from loading or interacting with a page.

  Every open tab has two processes on the server: one for the page, and one for its connection. Most
  tabs are idle most of the time, but an idle process isn't garbage collected, and we cache some
  things in the page's process that are only useful while it is rendering. For pages with many
  incidents, this adds up to several megabytes per tab.
  """

  import Phoenix.LiveView

  @delay_ms 3_000
  @message {__MODULE__, :release}

  def attach(socket) do
    if connected?(socket) do
      socket
      |> attach_hook(:release_memory_params, :handle_params, fn _params, _url, socket ->
        {:cont, schedule(socket)}
      end)
      |> attach_hook(:release_memory_event, :handle_event, fn _event, _params, socket ->
        {:cont, schedule(socket)}
      end)
      |> attach_hook(:release_memory, :handle_info, &handle_info/2)
    else
      socket
    end
  end

  defp schedule(socket) do
    if not Process.get(@message, false) do
      Process.put(@message, true)
      Process.send_after(self(), @message, @delay_ms)
    end

    socket
  end

  defp handle_info(@message, socket) do
    Process.delete(@message)
    Platform.Projects.clear_process_cache()
    Platform.Material.Attribute.clear_process_cache()

    # The connection has just encoded and compressed the page. We don't need to garbage collect our
    # own process, since LiveView hibernates it (see `hibernate_after` in `config.exs`).
    send(transport_pid(socket), :garbage_collect)

    {:halt, socket}
  end

  defp handle_info(_message, socket), do: {:cont, socket}
end
