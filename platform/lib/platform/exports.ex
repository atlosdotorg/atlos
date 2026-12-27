defmodule Platform.Exports do
  @moduledoc """
  Exports are files that contain incidents: spreadsheets with the results of a search, or archives with
  everything in a project.

  They're prepared in the background, since they can take long. Once they're ready, the user who
  requested them has a day to download them.
  """

  import Ecto.Query, warn: false

  alias Platform.Accounts.User
  alias Platform.Exports.{Archive, CSV, Export, Storage}
  alias Platform.Mailer
  alias Platform.Material
  alias Platform.Material.MediaSearch
  alias Platform.Notifications
  alias Platform.Permissions
  alias Platform.Projects
  alias Platform.Projects.ProjectMembership
  alias Platform.Repo
  alias Platform.Utils
  alias PlatformWeb.Router.Helpers, as: Routes

  require Logger

  @hours_available 24
  # Deployments interrupt exports, which counts as an attempt too
  @max_attempts 5

  @search_params MediaSearch.changeset().types |> Map.keys() |> Enum.map(&to_string/1)

  # If an export takes longer than this, the user probably isn't waiting for it anymore
  @email_after_seconds 60

  # How often we save the progress of an export. If it hasn't been saved in much longer, then the server
  # that was preparing it must have stopped.
  @progress_interval_ms 2_000
  @stuck_after_minutes 5

  @doc """
  Starts preparing an export. If the user is already waiting for the same export, returns that one.
  """
  def request_export(%User{} = user, type, params) when type in [:csv, :full] do
    params =
      case type do
        # The last two only affect how incidents are displayed
        :csv -> params |> Map.take(@search_params) |> Map.drop(["display", "page"])
        :full -> Map.take(params, ["project_id"])
      end

    with {:ok, project_id} <- cast_project_id(params["project_id"]),
         export = %Export{user_id: user.id, type: type, params: params, project_id: project_id},
         true <- permitted?(user, export) do
      Repo.transaction(fn ->
        # So that clicking twice doesn't start two exports
        Repo.one!(
          from(u in User, where: u.id == ^user.id, select: u.id, lock: "FOR NO KEY UPDATE")
        )

        find_active(export) || insert_and_schedule(export, user)
      end)
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp cast_project_id(id) when id in [nil, ""], do: {:ok, nil}
  defp cast_project_id(id), do: Ecto.UUID.cast(id)

  defp insert_and_schedule(export, user) do
    export = export |> Export.changeset(%{status: :queued}) |> Repo.insert!()
    export |> job() |> Oban.insert!()

    Platform.Auditor.log(
      :bulk_export,
      %{export_id: export.id, type: export.type, params: export.params},
      %{assigns: %{current_user: user}}
    )

    export
  end

  # Archives can take hours, so spreadsheets don't wait for them
  defp job(export) do
    queue = if export.type == :full, do: :full_exports, else: :csv_exports
    Platform.Workers.ExportWorker.new(%{"export_id" => export.id}, queue: queue)
  end

  defp find_active(export) do
    from(e in Export,
      where:
        e.user_id == ^export.user_id and e.type == ^export.type and
          e.status in [:queued, :running] and e.params == ^export.params,
      limit: 1
    )
    |> Repo.one()
  end

  @doc """
  The user's newest export of each type that contains the whole project, and that they are waiting for or can
  download. Exports of a search within the project aren't included.
  """
  def current_project_exports(%User{} = user, project_id) do
    from(e in Export,
      where: e.user_id == ^user.id and e.project_id == ^project_id,
      where: e.status in [:queued, :running, :complete],
      where: e.params == ^%{"project_id" => project_id},
      distinct: e.type,
      order_by: [desc: e.inserted_at, desc: e.id]
    )
    |> Repo.all()
    |> Enum.filter(&(Export.active?(&1) or can_download?(user, &1)))
    |> Map.new(&{&1.type, &1})
  end

  def get_export(id) do
    with {:ok, id} <- Ecto.UUID.cast(id), do: Repo.get(Export, id), else: (_ -> nil)
  end

  @doc """
  Whether the user can download the export (now). They might have lost access to some of its contents since
  they requested it.
  """
  def can_download?(%User{} = user, %Export{} = export) do
    export.user_id == user.id and export.status == :complete and
      DateTime.compare(export.expires_at, DateTime.utc_now()) == :gt and
      permitted?(user, export) and
      export.project_roles == project_roles(user, Map.keys(export.project_roles))
  end

  defp permitted?(user, %Export{type: :full} = export) do
    project = export.project_id && Projects.get_project(export.project_id)

    project != nil and Platform.FeatureFlags.feature_available?(:full_export) and
      Permissions.can_export_full?(user, project)
  end

  # Spreadsheets only contain what the user can see, but their names contain the project's code
  defp permitted?(_user, %Export{type: :csv, project_id: nil}), do: true

  defp permitted?(user, %Export{type: :csv} = export),
    do: can_view_project?(user, export.project_id)

  # What people can see in a project depends on their role
  defp project_roles(user, project_ids) do
    from(m in ProjectMembership,
      where: m.user_id == ^user.id and m.project_id in ^project_ids,
      select: {m.project_id, m.role}
    )
    |> Repo.all()
    |> Map.new(fn {id, role} -> {id, to_string(role)} end)
  end

  defp can_view_project?(user, project_id) do
    project = Projects.get_project(project_id)
    project != nil and Permissions.can_view_project?(user, project)
  end

  @doc """
  How the user can download the export. See `Platform.Exports.Storage.location/1`.
  """
  def location(%Export{file_key: key}), do: Storage.location(key)

  def filename(%Export{} = export) do
    project = export.project_id && Projects.get_project(export.project_id)
    extension = if export.type == :full, do: "zip", else: "csv"

    ["atlos-export", project && project.code, Date.to_iso8601(export.inserted_at)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("-")
    |> String.replace(~r/[^\w-]/, "")
    |> Kernel.<>("." <> extension)
  end

  @doc """
  Sends the calling process `{:export_updated, export}` whenever one of the user's exports changes.
  """
  def subscribe(%User{id: id}), do: Phoenix.PubSub.subscribe(Platform.PubSub, topic(id))

  defp topic(user_id), do: "exports:#{user_id}"

  # Does nothing if the export has changed since we loaded it. A server that lost its connection for a while
  # could otherwise interfere with the one that took over from it.
  defp save(export, attrs) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    from(e in Export,
      where: e.id == ^export.id and e.status == ^export.status and e.attempts == ^export.attempts,
      select: e
    )
    |> Repo.update_all(set: attrs |> Map.put(:updated_at, now) |> Map.to_list())
    |> case do
      {1, [export]} ->
        Phoenix.PubSub.broadcast(
          Platform.PubSub,
          topic(export.user_id),
          {:export_updated, export}
        )

        {:ok, export}

      {0, _} ->
        {:error, :changed}
    end
  end

  @doc """
  Prepares an export. Only meant to be called in the background, by `Platform.Workers.ExportWorker`.
  """
  def run(id) do
    # Only one process gets to update the status, so only one of them prepares the export
    with %Export{status: :queued} = export <- get_export(id),
         {:ok, export} <-
           save(export, %{status: :running, attempts: export.attempts + 1, incidents_done: 0}) do
      user = export.user_id && Repo.get(User, export.user_id)

      if user != nil and permitted?(user, export),
        do: attempt(export, user),
        else: fail(export)
    else
      _ -> :ok
    end
  end

  defp attempt(export, user) do
    result =
      try do
        prepare(export, user)
      catch
        kind, reason ->
          log_error("Preparing export #{export.id} failed", kind, reason, __STACKTRACE__)
          {:error, :failed}
      end

    case result do
      {:ok, export} ->
        notify(export, user)
        :ok

      {:error, _} when export.attempts >= @max_attempts ->
        fail(export)

      {:error, _} ->
        # Try again in a bit, in case the cause is temporary
        with {:ok, _} <- save(export, %{status: :queued}),
             do: {:snooze, 30 * export.attempts},
             else: (_ -> :ok)
    end
  end

  defp log_error(message, kind, reason, stacktrace) do
    # Leave out the arguments that functions were called with, since they can contain incidents
    stacktrace =
      Enum.map(stacktrace, fn
        {module, function, args, location} when is_list(args) ->
          {module, function, length(args), location}

        entry ->
          entry
      end)

    Logger.error(message <> ": " <> Exception.format(kind, reason, stacktrace))
  end

  defp prepare(export, user) do
    ids =
      MediaSearch.changeset(export.params)
      |> then(&MediaSearch.search_query(Material.Media, &1, user))
      |> elem(0)
      |> MediaSearch.filter_viewable(user)
      |> Material.query_media_and_project_ids(for_user: user)

    project_ids = Enum.uniq(Enum.map(ids, &elem(&1, 1)) ++ List.wrap(export.project_id))

    # Links to this file are only given to people who are allowed to see it, but make them unguessable
    # anyway. If we're trying again, this replaces what the previous attempt might have left behind.
    key = export.file_key || "exports/#{export.id}/#{Ecto.UUID.generate()}/#{filename(export)}"

    if export.upload_id, do: Storage.abort_upload(key, export.upload_id)

    with {:ok, export} <-
           save(export, %{
             # So that we delete the file even if we are interrupted
             file_key: key,
             upload_id: nil,
             incidents_total: length(ids),
             project_roles: project_roles(user, project_ids)
           }) do
      progress = :ets.new(:progress, [:public])
      on_progress = &:ets.insert(progress, Map.to_list(&1))

      size =
        export
        |> contents(user, ids, on_progress)
        |> with_progress(export, progress, fn contents ->
          Storage.store!(key, contents,
            content_type: if(export.type == :full, do: "application/zip", else: "text/csv"),
            content_disposition: ~s(attachment; filename="#{filename(export)}"),
            on_start: fn upload_id -> {:ok, _} = save(export, %{upload_id: upload_id}) end
          )
        end)

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      save(
        export,
        Map.merge(Map.new(:ets.tab2list(progress)), %{
          status: :complete,
          upload_id: nil,
          incidents_done: length(ids),
          file_size: size,
          completed_at: now,
          expires_at: DateTime.add(now, @hours_available * 3600)
        })
      )
    end
  end

  defp contents(%Export{type: :csv}, user, ids, on_progress),
    do: CSV.stream(ids, user, on_progress)

  defp contents(%Export{type: :full} = export, user, ids, on_progress) do
    project = Projects.get_project!(export.project_id)
    Archive.stream(Enum.map(ids, &elem(&1, 0)), project, user, on_progress)
  end

  # Saves the progress while `store` consumes the contents. This happens in another process, since it also
  # shows that we're still working on the export while we wait for a large file.
  defp with_progress(contents, export, progress, store) do
    reporter = Task.async(fn -> report_progress(export, progress) end)

    try do
      contents
      |> Stream.each(fn _ ->
        # It only stops by itself if another server has taken over, or if the export was deleted
        if not Process.alive?(reporter.pid), do: raise("No longer responsible for this export")
      end)
      |> store.()
    after
      send(reporter.pid, :stop)
      Task.await(reporter, :infinity)
    end
  end

  defp report_progress(export, progress) do
    receive do
      :stop -> :ok
    after
      @progress_interval_ms ->
        result =
          try do
            save(export, Map.new(:ets.tab2list(progress)))
          rescue
            # The database might be back next time
            _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:ok, export}
          end

        with {:ok, _} <- result, do: report_progress(export, progress)
    end
  end

  defp fail(export) do
    with {:ok, %Export{user_id: user_id} = export} when user_id != nil <-
           save(export, %{status: :failed, params: %{}}),
         %User{} = user <- Repo.get(User, user_id) do
      Notifications.send_message_notification_to_user(
        user,
        "We couldn't prepare your export#{of_project(export, &Utils.escape_markdown_string/1)}. Please try again, or contact us if this keeps happening."
      )
    end

    :ok
  end

  # The link requires the user to log in, and checks whether they still have access. We don't send links to
  # the file itself, since anyone could use those.
  defp notify(export, user) do
    path = Routes.export_path(PlatformWeb.Endpoint, :download, export.id)
    url = Routes.export_url(PlatformWeb.Endpoint, :download, export.id)
    name = if export.type == :full, do: "full project export", else: "export"
    escape = &Utils.escape_markdown_string/1

    # What people search for can be sensitive, so emails don't mention it
    without_search = %{export | params: Map.delete(export.params, "query")}

    Notifications.send_message_notification_to_user(
      user,
      "Your [#{name}](#{path})#{of_contents(export, escape)} is ready. Please download it in the next #{@hours_available} hours, after which it will be deleted."
    )

    if DateTime.diff(export.completed_at, export.inserted_at) > @email_after_seconds do
      Mailer.construct_and_send(user.email, "Your Atlos export is ready", """
      Your Atlos #{name}#{of_contents(without_search)} is ready. You can download it here:

      #{url}

      Please download it in the next #{@hours_available} hours, after which it will be deleted.
      """)
    end
  end

  # So that people can tell their exports apart
  defp of_contents(export, format \\ & &1)
  defp of_contents(%Export{type: :full} = export, format), do: of_project(export, format)

  defp of_contents(%Export{type: :csv, incidents_total: total} = export, format) do
    query = String.trim(export.params["query"] || "")
    project = export.project_id && Projects.get_project(export.project_id)

    Enum.join([
      " of #{Formatter.format_number(total)} #{Utils.pluralize(total, "incident")}",
      if(query != "", do: " matching “#{query |> Utils.truncate(80) |> format.()}”"),
      if(project, do: " in #{format.(project.name)}")
    ])
  end

  # Exports of incidents from several projects don't have one.
  defp of_project(export, format) do
    case export.project_id && Projects.get_project(export.project_id) do
      nil -> ""
      project -> " of #{format.(project.name)}"
    end
  end

  @doc """
  Deletes the files of exports that have expired, and resumes exports that were interrupted, e.g., by a
  deployment.
  """
  def clean_up() do
    now = DateTime.utc_now()
    stuck_since = DateTime.add(now, -@stuck_after_minutes * 60)

    # Exports can also be interrupted while they're queued, just before or after an attempt
    waiting_jobs =
      from(j in Oban.Job,
        where: j.state in ["available", "scheduled", "retryable"],
        where: fragment("?->>'export_id' = ?::text", j.args, parent_as(:export).id)
      )

    from(e in Export,
      as: :export,
      where: e.status in [:queued, :running] and e.updated_at < ^stuck_since,
      where: e.status == :running or not exists(waiting_jobs)
    )
    |> each_safely(fn export ->
      if export.attempts >= @max_attempts, do: fail(export), else: resume(export)
    end)

    from(e in Export,
      where: not is_nil(e.file_key),
      where:
        e.status == :failed or
          (e.status == :complete and (e.expires_at < ^now or is_nil(e.user_id)))
    )
    |> each_safely(fn export ->
      # If this fails, we'll try again next time
      if export.upload_id, do: Storage.abort_upload(export.file_key, export.upload_id)
      :ok = Storage.delete(export.file_key)

      # What people searched for can be sensitive, so don't keep it for longer than necessary
      status = if export.status == :failed, do: :failed, else: :expired
      save(export, %{status: status, file_key: nil, upload_id: nil, params: %{}})
    end)
  end

  # One export's problems shouldn't affect the others
  defp each_safely(query, fun) do
    for export <- Repo.all(query) do
      try do
        fun.(export)
      catch
        kind, reason ->
          log_error("Cleaning up export #{export.id} failed", kind, reason, __STACKTRACE__)
      end
    end

    :ok
  end

  defp resume(export) do
    Repo.transaction(fn ->
      with {:ok, export} <- save(export, %{status: :queued}) do
        # Oban doesn't know that the server that was executing it stopped
        from(j in Oban.Job,
          where: j.state == "executing" and fragment("?->>'export_id' = ?", j.args, ^export.id)
        )
        |> Repo.delete_all()

        export |> job() |> Oban.insert!()
      end
    end)
  end
end
