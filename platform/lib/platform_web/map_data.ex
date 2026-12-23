defmodule PlatformWeb.MapData do
  @moduledoc """
  Prepares incidents for display on a map (see `PlatformWeb.Components.map_events/1`).
  """

  # Roughly one meter, in degrees
  @max_offset 0.000009
  @default_color "#60a5fa"

  @doc """
  Converts the results of `Platform.Material.query_media_map_data/2` into points for the map.
  Incidents without a geolocation are ignored.

  Incidents at exactly the same location are each moved by up to a meter, so that all of them can be
  clicked. An incident is always moved by the same amount.
  """
  def to_points(incidents) do
    located =
      for %{geolocation: %{coordinates: {lon, lat}}} = incident <- incidents,
          is_number(lon) and is_number(lat) do
        {incident, {lon, lat}}
      end

    counts = Enum.frequencies_by(located, fn {_, location} -> location end)

    Enum.map(located, fn {incident, location} ->
      {lon, lat} =
        if Map.fetch!(counts, location) > 1, do: offset(location, incident.id), else: location

      %{
        slug: incident.slug,
        lon: lon,
        lat: lat,
        color: incident.display_color || @default_color
      }
    end)
  end

  @doc """
  Encodes points compactly, since a map can have tens of thousands: each is an array of the slug,
  longitude, latitude, and index into the list of colors. Decoded in `map.js`.
  """
  def encode(points) do
    colors = points |> Enum.map(& &1.color) |> Enum.uniq()
    color_index = colors |> Enum.with_index() |> Map.new()

    Jason.encode!(%{
      colors: colors,
      points:
        Enum.map(points, fn point ->
          # Seven decimal places is about a centimeter
          [point.slug, round7(point.lon), round7(point.lat), color_index[point.color]]
        end)
    })
  end

  defp offset({lon, lat}, id) do
    hash = :erlang.phash2(id)
    state = :rand.seed_s(:exsss, {hash, hash, hash})
    {lat_offset, state} = :rand.uniform_s(state)
    {lon_offset, _} = :rand.uniform_s(state)

    {lon + lon_offset * @max_offset, lat + lat_offset * @max_offset}
  end

  defp round7(number), do: Float.round(number * 1.0, 7)
end
