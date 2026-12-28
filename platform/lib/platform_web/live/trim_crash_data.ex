defmodule PlatformWeb.TrimCrashData do
  @moduledoc """
  Keeps a page's data out of its crash reports.

  When no function clause matches, Erlang puts the arguments of the call in the stacktrace. For a
  LiveView, these include the socket, and thereby everything on the page. The stacktrace is part of
  the process' exit reason, so it's copied to the logger, to AppSignal, and to every process that is
  linked to the page, such as its supervisor. Copying also duplicates any data that is shared within
  the page, so a page of a few megabytes can take up more than a hundred in each of these processes.
  They run for as long as the application does, and are rarely garbage collected while they're idle.

  `use` this module in a LiveView or a live component to replace the arguments in the stacktraces of
  its callbacks with their number. Errors are otherwise raised and reported as usual.

  This doesn't cover errors that are raised while evaluating a template, or data that is part of the
  error itself (e.g., the map in a `KeyError`).
  """

  @callbacks [
    mount: 1,
    mount: 3,
    update: 2,
    update_many: 1,
    handle_params: 3,
    handle_event: 3,
    handle_info: 2,
    handle_async: 3,
    handle_call: 3,
    handle_cast: 2
  ]

  defmacro __using__(_opts) do
    quote do
      @before_compile PlatformWeb.TrimCrashData
    end
  end

  defmacro __before_compile__(env) do
    for {name, arity} <- @callbacks, Module.defines?(env.module, {name, arity}, :def) do
      args = Macro.generate_arguments(arity, __MODULE__)

      quote do
        defoverridable [{unquote(name), unquote(arity)}]

        def unquote(name)(unquote_splicing(args)) do
          super(unquote_splicing(args))
        catch
          kind, reason ->
            :erlang.raise(kind, reason, PlatformWeb.TrimCrashData.trim(__STACKTRACE__))
        end
      end
    end
  end

  @doc "Replaces the arguments in a stacktrace with their number."
  def trim(stacktrace) do
    Enum.map(stacktrace, fn
      {module, function, args, location} when is_list(args) ->
        {module, function, length(args), location}

      {function, args, location} when is_list(args) ->
        {function, length(args), location}

      entry ->
        entry
    end)
  end
end
