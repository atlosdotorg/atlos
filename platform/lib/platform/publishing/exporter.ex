defmodule Platform.Publishing.Exporter do
  @moduledoc """
  Packs a `Platform.Publishing.PublicSite` into a ZIP that can be put on any web
  host.
  """

  require Logger

  alias Platform.Material
  alias Platform.Publishing.FileCleaner
  alias Platform.Publishing.PublicSite
  alias Platform.Publishing.PublicSite.FileCopy
  alias Platform.Publishing.Renderer
  alias PlatformWeb.HTTPDownload

  @chunk_size 65_536
  # Converting photos and videos is heavy, so one export can't use every core
  @concurrency 3

  @doc "The name of the folder in the ZIP, and of the ZIP itself."
  def name(%PublicSite{} = site),
    do: "#{String.downcase(site.project.code)}-site-#{site.page.published_on}"

  @doc """
  Streams the ZIP. Media is copied and cleaned while the stream is read, so
  memory use doesn't depend on the size of the project.
  """
  def stream(%PublicSite{} = site) do
    # Up front, so that a missing bundle is an error rather than a broken ZIP
    bundle = Renderer.bundle()

    Stream.resource(
      fn ->
        dir = Path.join(System.tmp_dir!(), "atlos-site-#{Ecto.UUID.generate()}")
        File.mkdir_p!(dir)
        {:ok, missing} = Agent.start_link(fn -> [] end)
        {:entries, dir, missing}
      end,
      fn
        {:entries, dir, missing} -> {entries(site, bundle, dir, missing), {:done, dir, missing}}
        done -> {:halt, done}
      end,
      fn {_, dir, missing} ->
        Agent.stop(missing)
        File.rm_rf!(dir)
      end
    )
    |> Zstream.zip(zip64: true)
  end

  defp entries(site, bundle, dir, missing) do
    root = name(site)

    page = [
      # Browsers and servers go by the page, so it comes first
      Zstream.entry("#{root}/site/index.html", [Renderer.index_html(site)])
      | Enum.map(bundle, fn {path, local} ->
          Zstream.entry("#{root}/site/#{path}", read(local))
        end)
    ]

    media =
      site.files
      |> Task.async_stream(&{&1, clean_copy(&1, dir)},
        max_concurrency: @concurrency,
        ordered: true,
        timeout: :infinity
      )
      |> Stream.flat_map(fn
        {:ok, {_copy, {:ok, written}}} ->
          Enum.map(written, fn {path, local} ->
            # Media is compressed already
            Zstream.entry("#{root}/site/#{path}", read(local, delete: true),
              coder: Zstream.Coder.Stored
            )
          end)

        {:ok, {copy, :error}} ->
          Agent.update(missing, &[copy.path | &1])
          []
      end)

    # Last, because only now do we know which files made it
    rest =
      Stream.flat_map([:rest], fn _ ->
        missing = Agent.get(missing, & &1)

        [
          Zstream.entry("#{root}/site/data.js", Renderer.data_js(site, MapSet.new(missing))),
          Zstream.entry("#{root}/READ ME FIRST.txt", [read_me(site, missing)])
        ]
      end)

    Stream.concat([page, header(site, dir, missing), media, rest])
  end

  # It was cleaned when it was uploaded
  defp header(%PublicSite{page: %{header_image: nil}}, _, _), do: []

  defp header(%PublicSite{page: %{header_image: %{path: path}}} = site, dir, missing) do
    Stream.flat_map([:header], fn _ ->
      local = Path.join(dir, "header")

      try do
        fetch_url!(site.header_url, local)

        [
          Zstream.entry("#{name(site)}/site/#{path}", read(local, delete: true),
            coder: Zstream.Coder.Stored
          )
        ]
      rescue
        error ->
          Logger.warning("Could not publish a header image: #{Exception.message(error)}")
          Agent.update(missing, &[path | &1])
          []
      end
    end)
  end

  @doc """
  Fetches a stored file and writes its clean public copies into `dir`.

  Returns `{:ok, [{public_path, local_path}]}` or `:error`. Never falls back to
  the original.
  """
  def clean_copy(%FileCopy{} = copy, dir, opts \\ []) do
    original = Path.join(dir, "original-#{copy.artifact_id}")
    output = Path.join(dir, String.replace(copy.path, "/", "-"))
    small = copy.thumbnail && Path.join(dir, String.replace(copy.thumbnail, "/", "-"))
    only = Keyword.get(opts, :only)

    try do
      fetch!(copy, original)

      with :ok <-
             if(only == :thumbnail, do: :ok, else: FileCleaner.clean(copy.kind, original, output)),
           :ok <-
             if(is_nil(small), do: :ok, else: FileCleaner.thumbnail(copy.kind, original, small)) do
        {:ok,
         Enum.reject(
           [
             only != :thumbnail && {copy.path, output},
             small && {copy.thumbnail, small}
           ],
           &(&1 in [nil, false])
         )}
      end
    rescue
      error ->
        Logger.warning(
          "Could not publish artifact #{copy.artifact_id}: #{Exception.message(error)}"
        )

        :error
    after
      File.rm(original)
    end
  end

  defp fetch!(copy, path) do
    %{id: copy.artifact_id, file_location: copy.file_location}
    |> Material.media_version_artifact_location()
    |> fetch_url!(path)
  end

  @doc "Copies a stored file, given its address, to `path`."
  def fetch_url!(url, path) do
    if Application.get_env(:waffle, :storage) == Waffle.Storage.Local and
         not String.starts_with?(url, "https://") do
      # In development, uploads are in the working directory
      %URI{path: "/" <> stored} = URI.parse(url)
      stored |> URI.decode() |> File.cp!(path)
    else
      url |> HTTPDownload.stream!() |> Stream.into(File.stream!(path)) |> Stream.run()
    end
  end

  defp read(path, opts \\ []) do
    Stream.resource(
      fn -> File.open!(path, [:read, :binary, :raw]) end,
      fn file ->
        case :file.read(file, @chunk_size) do
          {:ok, data} -> {[data], file}
          :eof -> {:halt, file}
        end
      end,
      fn file ->
        File.close(file)
        if Keyword.get(opts, :delete, false), do: File.rm(path)
      end
    )
  end

  defp read_me(site, missing) do
    """
    #{site.project.name}: public site
    Exported from Atlos on #{site.page.published_on}

    HOW TO PUBLISH
    Upload everything inside the "site" folder to any web host, such as Netlify,
    Cloudflare Pages, GitHub Pages or your own server. Nothing needs to be
    installed. To look at it first, open site/index.html in a browser.

    Do not upload this file. It is for you.

    TO UPDATE OR TAKE DOWN
    The site is a copy. Changes in Atlos do not reach it until you export and
    upload again. Delete the old files first, so that anything you have since
    removed is gone from your host too.

    #{left_out(site, missing)}
    """
  end

  defp left_out(site, missing) do
    by_path =
      for incident <- site.incidents,
          source <- incident.sources,
          file <- source.files,
          into: %{},
          do: {file.path, incident.display_id}

    lines =
      Enum.map(site.left_out, &"- #{&1.incident}: #{reason(&1.reason)}") ++
        Enum.map(Enum.sort(missing), &"- #{by_path[&1]}: a file could not be read or converted")

    if lines == [] do
      "FILES LEFT OUT\nNone."
    else
      "FILES LEFT OUT\n" <> Enum.join(lines, "\n")
    end
  end

  def reason(:uploaded_document),
    do: "an uploaded PDF, because it can name its author and Atlos can't remove that"

  def reason(:file_type), do: "a file of a type that can't be shown safely on a website"
end
