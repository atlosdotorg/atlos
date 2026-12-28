defmodule Platform.Publishing.Renderer do
  @moduledoc """
  Turns a `Platform.Publishing.PublicSite` into the pages of a static site.

  The site is one page plus a data file. The page's code is the same for every
  project: it is built from `assets/publishing` into `priv/publishing` by
  `mix assets.deploy`.
  """

  alias Platform.Publishing.PublicSite

  @doc """
  The files that are the same for every site, as `{public_path, local_path}`.
  """
  def bundle() do
    dir = bundle_dir()

    files =
      dir
      |> Path.join("**/*")
      |> Path.wildcard()
      |> Enum.filter(&File.regular?/1)
      |> Enum.map(&{"assets/" <> Path.relative_to(&1, dir), &1})

    if not List.keymember?(files, "assets/site.js", 0) do
      raise "The public site's code has not been built. Run `mix assets.deploy`, or `mix esbuild publishing`."
    end

    files
  end

  defp bundle_dir() do
    Application.get_env(:platform, :publishing_bundle_dir) ||
      Application.app_dir(:platform, "priv/publishing")
  end

  @doc "The site's only page."
  def index_html(%PublicSite{} = site) do
    title = escape(site.project.name)
    description = site |> summary() |> escape()

    """
    <!doctype html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>#{title}</title>
        <meta name="description" content="#{description}" />
        <meta property="og:title" content="#{title}" />
        <meta property="og:description" content="#{description}" />
        <meta property="og:type" content="website" />
        <meta name="referrer" content="strict-origin-when-cross-origin" />
        <link rel="stylesheet" href="assets/site.css" />
        <script defer src="data.js"></script>
        <script defer src="assets/site.js"></script>
      </head>
      <body>
        <noscript>This site needs JavaScript to show its map and incidents.</noscript>
      </body>
    </html>
    """
  end

  defp summary(%PublicSite{page: %{intro: %{text: text}}}) when text != "",
    do: String.slice(text, 0, 300)

  defp summary(site), do: String.slice(site.project.description || "", 0, 300)

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  @doc """
  The site's data, as a script rather than JSON so that the site also works when
  opened straight from a folder.

  Files whose paths are in `missing` could not be copied, and are left out.
  """
  def data_js(%PublicSite{} = site, missing \\ MapSet.new()) do
    ["window.SITE=", Jason.encode!(data(site, missing), escape: :html_safe), ";\n"]
  end

  # Every key is written out here, so that nothing is published by being added
  # to a struct. Incidents refer to fields by position to keep the file small.
  defp data(site, missing) do
    fields = used_fields(site)
    positions = fields |> Enum.with_index() |> Map.new(fn {field, i} -> {field.id, i} end)

    %{
      name: site.project.name,
      code: site.project.code,
      description: site.project.description,
      intro: site.page.intro && Map.take(site.page.intro, [:headline, :text]),
      header: header(site.page.header_image, missing),
      contact: site.page.corrections_contact,
      map: %{provider: site.page.map_provider, style: site.page.map_style_url},
      published: site.page.published_on,
      fields: Enum.map(fields, &Map.take(&1, [:id, :label, :type])),
      incidents: Enum.map(site.incidents, &incident(&1, positions, missing))
    }
  end

  defp header(nil, _), do: nil

  defp header(image, missing),
    do: if(not MapSet.member?(missing, image.path), do: Map.take(image, [:path, :style]))

  defp used_fields(site) do
    site.incidents
    |> Enum.flat_map(& &1.fields)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(& &1.position)
  end

  defp incident(incident, positions, missing) do
    %{
      slug: incident.slug,
      ref: incident.display_id,
      title: incident.description,
      fields: Map.new(incident.fields, &{Map.fetch!(positions, &1.id), &1.value}),
      sources:
        Enum.map(incident.sources, fn source ->
          %{url: source.url, files: source.files |> present(missing) |> Enum.map(&file/1)}
          |> drop_empty()
        end)
    }
    |> then(&if incident.graphic, do: Map.put(&1, :graphic, true), else: &1)
  end

  defp present(files, missing), do: Enum.reject(files, &MapSet.member?(missing, &1.path))

  defp file(file),
    do: drop_empty(%{path: file.path, small: file.thumbnail, kind: file.kind})

  defp drop_empty(map), do: Map.reject(map, fn {_, value} -> value in [nil, []] end)
end
