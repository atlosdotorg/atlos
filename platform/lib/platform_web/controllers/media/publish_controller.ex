defmodule PlatformWeb.PublishController do
  @moduledoc """
  Lets project owners preview their public site and download it as a ZIP. See
  `Platform.Publishing`.
  """

  use PlatformWeb, :controller

  alias Platform.Auditor
  alias Platform.Material
  alias Platform.Permissions
  alias Platform.Projects
  alias Platform.Publishing
  alias Platform.Publishing.Exporter
  alias Platform.Publishing.{Renderer, Settings}
  alias PlatformWeb.Errors.NotFound

  def download(conn, %{"id" => id} = params) do
    project = get_project!(conn, id)

    case build(conn, project) do
      {:ok, site} ->
        # Built first, so that a problem is an error page and not a broken ZIP
        zip = Exporter.stream(site)

        Auditor.log(
          :site_exported,
          %{project_id: project.id, incidents: length(site.incidents), files: length(site.files)},
          conn
        )

        conn =
          conn
          |> put_download_started(params["token"])
          |> put_resp_content_type("application/zip")
          |> put_resp_header(
            "content-disposition",
            ~s(attachment; filename="#{Exporter.name(site)}.zip")
          )
          |> send_chunked(:ok)

        # Reducing also cleans up if the reader goes away halfway
        Enum.reduce_while(zip, conn, fn data, conn ->
          case chunk(conn, data) do
            {:ok, conn} -> {:cont, conn}
            {:error, _} -> {:halt, conn}
          end
        end)

      {:error, _} ->
        conn
        |> put_flash(:error, "The site isn't ready to publish yet. See what's left to do below.")
        |> redirect(to: "/projects/#{project.id}/publish")
    end
  end

  # Tells the page that asked that its download has started. The page has to read it.
  defp put_download_started(conn, token) do
    if is_binary(token) and token =~ ~r/\A[0-9a-f]{1,64}\z/ do
      put_resp_cookie(conn, "publish_download", token,
        http_only: false,
        same_site: "Lax",
        max_age: 60
      )
    else
      conn
    end
  end

  def preview(conn, %{"id" => id} = params) do
    project = get_project!(conn, id)
    conn = put_resp_header(conn, "cache-control", "private, no-store")

    case Map.get(params, "path", []) do
      [] ->
        # The page's own addresses are relative, so they need the slash
        if String.ends_with?(conn.request_path, "/") do
          page(conn, project, "text/html", &Renderer.index_html/1)
        else
          redirect(conn, to: conn.request_path <> "/")
        end

      ["data.js"] ->
        conn |> allow_own_scripts() |> page(project, "text/javascript", &Renderer.data_js/1)

      ["assets", _] = path ->
        conn |> allow_own_scripts() |> send_bundled(Enum.join(path, "/"))

      ["header", _] = path ->
        send_header(conn, project, Enum.join(path, "/"))

      ["media", slug, _] = path ->
        send_media(conn, project, slug, Enum.join(path, "/"))

      _ ->
        raise NotFound, "Not found"
    end
  end

  # Phoenix refuses to send scripts to plain page loads, because any other website
  # could load them as its visitor and read what's inside. The preview's data
  # isn't public yet, so this is allowed only if the browser says that it was
  # the preview itself that asked.
  defp allow_own_scripts(conn) do
    if get_req_header(conn, "sec-fetch-site") == ["same-origin"],
      do: put_private(conn, :plug_skip_csrf_protection, true),
      else: conn
  end

  defp get_project!(conn, id) do
    project = Projects.get_project!(id)

    if Permissions.can_publish_project?(conn.assigns.current_user, project) do
      project
    else
      raise NotFound, "Not found"
    end
  end

  defp build(conn, project),
    do: Publishing.build(project, Publishing.get_settings(project), conn.assigns.current_user)

  # Until the owner has decided about photos and videos, the preview leaves them out.
  # The site can't be downloaded like that.
  defp build_preview(conn, project, opts \\ []) do
    settings = Publishing.get_settings(project)

    settings =
      if Settings.complete?(settings), do: settings, else: %{settings | source_media: :links}

    Publishing.build(project, settings, conn.assigns.current_user, opts)
  end

  defp page(conn, project, content_type, render) do
    case build_preview(conn, project) do
      {:ok, site} ->
        conn |> put_resp_content_type(content_type) |> send_resp(200, render.(site))

      {:error, _} ->
        conn
        |> put_flash(:error, "The site isn't ready to preview yet. See what's left to do below.")
        |> redirect(to: "/projects/#{project.id}/publish")
    end
  end

  defp send_bundled(conn, path) do
    case List.keyfind(Renderer.bundle(), path, 0) do
      {_, local} ->
        conn
        |> put_resp_content_type(MIME.from_path(path))
        # The same for everyone, and loaded again after each change on the Publish page
        |> put_resp_header("cache-control", "private, max-age=600")
        |> send_file(200, local)

      nil ->
        raise NotFound, "Not found"
    end
  end

  # Asked for by the Publish page too, even while the site itself can't be built
  defp send_header(conn, project, path) do
    settings = Publishing.get_settings(project)
    if path != Publishing.header_path(settings), do: raise(NotFound, "Not found")

    local = Path.join(System.tmp_dir!(), "atlos-header-#{Ecto.UUID.generate()}")

    try do
      project |> Publishing.header_url(settings) |> Exporter.fetch_url!(local)

      conn
      |> put_resp_content_type(MIME.from_path(path))
      |> put_resp_header("cache-control", "private, max-age=600")
      |> send_resp(200, File.read!(local))
    after
      File.rm(local)
    end
  end

  # Only a path that would be published can be asked for. Pictures are cleaned
  # just as they are for the ZIP, so the owner sees exactly what readers will.
  defp send_media(conn, project, slug, path) do
    with {:ok, site} <- build_preview(conn, project, only: slug),
         %{} = copy <- Enum.find(site.files, &(path in [&1.path, &1.thumbnail])) do
      cond do
        path == copy.thumbnail -> send_clean(conn, copy, path, only: :thumbnail)
        copy.kind == :image -> send_clean(conn, copy, path, [])
        # Converting a whole video for each look would take too long
        true -> redirect(conn, external: stored_url(copy))
      end
    else
      _ -> raise NotFound, "Not found"
    end
  end

  defp stored_url(copy),
    do:
      Material.media_version_artifact_location(%{
        id: copy.artifact_id,
        file_location: copy.file_location
      })

  defp send_clean(conn, copy, path, opts) do
    dir = Path.join(System.tmp_dir!(), "atlos-preview-#{Ecto.UUID.generate()}")
    File.mkdir_p!(dir)

    try do
      with {:ok, written} <- Exporter.clean_copy(copy, dir, opts),
           {_, local} <- List.keyfind(written, path, 0) do
        conn
        |> put_resp_content_type(MIME.from_path(path))
        |> put_resp_header("cache-control", "private, max-age=600")
        |> send_resp(200, File.read!(local))
      else
        _ -> raise NotFound, "Not found"
      end
    after
      File.rm_rf!(dir)
    end
  end
end
