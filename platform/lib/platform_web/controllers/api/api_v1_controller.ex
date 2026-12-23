defmodule PlatformWeb.APIV1Controller do
  use PlatformWeb, :controller
  require Ecto.Query

  alias Platform.Material

  defp sign_value(value, api_token) do
    if is_nil(value) do
      nil
    else
      Phoenix.Token.sign(PlatformWeb.Endpoint, api_token, Jason.encode!(value))
    end
  end

  defp extract_value(value, api_token) do
    with {:ok, encoded_value} <-
           Phoenix.Token.verify(PlatformWeb.Endpoint, api_token, value, max_age: 86400),
         {:ok, decoded_value} <- Jason.decode(encoded_value) do
      {:ok, decoded_value}
    else
      _ -> {:error, "unable to verify or parse pagination information"}
    end
  end

  defp pagination_api(conn, params, pagination_function) do
    token = conn.assigns.token.value
    cursor_unverified = Map.get(params, "cursor")

    cursor_result =
      if is_nil(cursor_unverified) do
        {:ok, nil}
      else
        extract_value(cursor_unverified, token)
      end

    with {:ok, page} <- cursor_result do
      results =
        pagination_function.(
          sort: "modified_desc",
          after: page,
          # We don't report the total
          include_total_count: false
        )

      json(conn, %{
        results: results.entries,
        next:
          if(is_nil(results.metadata.after),
            do: nil,
            else: sign_value(results.metadata.after, token)
          ),
        previous:
          if(is_nil(results.metadata.before),
            do: nil,
            else: sign_value(results.metadata.before, token)
          )
      })
    else
      {:error, message} -> json(conn, %{error: message})
    end
  end

  def media_versions(conn, params) do
    pagination_api(conn, params, fn opts ->
      Material.query_media_versions_paginated(
        Material.MediaVersion
        |> Ecto.Query.order_by(desc: :inserted_at),
        Keyword.put(opts, :preload_media, false)
      )
    end)
  end

  def media(conn, params) do
    pagination_api(conn, params, fn opts ->
      Material.query_media_paginated(
        Material.Media
        |> Ecto.Query.order_by(desc: :inserted_at),
        Keyword.put(opts, :preload_updates, false)
      )
      |> Map.update!(:entries, &Material.preencode_projects/1)
    end)
  end
end
