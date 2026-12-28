defmodule PlatformWeb.CrashTest do
  use PlatformWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias PlatformWeb.TrimCrashData

  setup :register_and_log_in_user

  defmodule Component do
    use PlatformWeb, :live_component

    def update(%{fail_with: value}, _socket), do: throw(value)
    def handle_event("known", _params, socket), do: {:noreply, helper(:known, socket)}
    def handle_event("nested", _params, socket), do: {:noreply, helper(:unknown, socket)}
    def render(assigns), do: ~H"<div></div>"

    defp helper(:known, socket), do: socket
  end

  defp crash(view, message) do
    Process.flag(:trap_exit, true)
    ref = Process.monitor(view.pid)

    capture_log(fn ->
      send(view.pid, message)
      assert_receive {:DOWN, ^ref, :process, _, reason}, 5_000
      send(self(), {:reason, reason})
    end)

    assert_received {:reason, reason}
    reason
  end

  defp assert_no_arguments(stacktrace) do
    for {_module, _function, arity, _location} <- stacktrace, do: assert(is_integer(arity))
  end

  test "a page that crashes doesn't pass on its data", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/incidents")

    assert {:function_clause, stacktrace} = crash(view, :unexpected)
    assert [{PlatformWeb.MediaLive.Index, _, 2, _} | _] = stacktrace
    assert_no_arguments(stacktrace)
  end

  test "an event that a page doesn't expect doesn't pass on its data", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/incidents")

    message = %Phoenix.Socket.Message{
      topic: "lv:" <> view.id,
      event: "event",
      ref: "1",
      payload: %{"type" => "click", "event" => "unexpected", "value" => %{}}
    }

    assert {:function_clause, stacktrace} = crash(view, message)
    assert [{PlatformWeb.MediaLive.Index, _, 3, _} | _] = stacktrace
    assert_no_arguments(stacktrace)
  end

  test "covers live components, and the functions that they call" do
    socket = %Phoenix.LiveView.Socket{}
    assert {:noreply, ^socket} = Component.handle_event("known", %{}, socket)

    for event <- ["unexpected", "nested"] do
      stacktrace =
        try do
          Component.handle_event(event, %{}, socket)
        rescue
          FunctionClauseError -> __STACKTRACE__
        end

      assert [{Component, _, arity, _} | _] = stacktrace
      assert is_integer(arity)
      assert_no_arguments(stacktrace)
    end
  end

  test "preserves values that are thrown" do
    assert catch_throw(Component.update(%{fail_with: :value}, nil)) == :value
  end

  test "trims every kind of stacktrace entry" do
    fun = &Enum.count/1

    assert TrimCrashData.trim([{M, :f, [1, 2], []}, {M, :g, 1, []}, {fun, [1], []}]) ==
             [{M, :f, 2, []}, {M, :g, 1, []}, {fun, 1, []}]
  end

  test "pages ignore stray messages from Memoize", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/incidents")

    send(view.pid, {self(), :failed})
    send(view.pid, {self(), :completed})

    assert render(view) =~ "Incidents"
  end
end
