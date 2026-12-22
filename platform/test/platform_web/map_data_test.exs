defmodule PlatformWeb.MapDataTest do
  use ExUnit.Case, async: true

  alias PlatformWeb.MapData

  defp incident(id, location, attrs \\ %{}) do
    Map.merge(
      %{
        id: id,
        slug: "SLUG#{id}",
        geolocation: location && %Geo.Point{coordinates: location, srid: 4326},
        display_color: "#ff0000"
      },
      attrs
    )
  end

  test "to_points/1 skips incidents without a location, and has a default color" do
    points = MapData.to_points([incident(1, nil), incident(2, {30.5, 50}, %{display_color: nil})])
    assert points == [%{slug: "SLUG2", lon: 30.5, lat: 50, color: "#60a5fa"}]
  end

  test "to_points/1 separates incidents at the same location, consistently" do
    incidents = [incident(1, {30.5, 50.25}), incident(2, {30.5, 50.25}), incident(3, {1.0, 2.0})]
    [a, b, c] = MapData.to_points(incidents)

    assert {a.lon, a.lat} != {b.lon, b.lat}

    for point <- [a, b] do
      assert_in_delta point.lon, 30.5, 0.00001
      assert_in_delta point.lat, 50.25, 0.00001
    end

    assert {c.lon, c.lat} == {1.0, 2.0}
    assert [a, b, c] == MapData.to_points(incidents)
  end

  test "encode/1" do
    encoded =
      [
        incident(1, {30.123456789, 50}),
        incident(2, {-1.5, 2.5}, %{display_color: "#00ff00"}),
        incident(3, {3.0, 4.0})
      ]
      |> MapData.to_points()
      |> MapData.encode()

    assert Jason.decode!(encoded) == %{
             "colors" => ["#ff0000", "#00ff00"],
             "points" => [
               ["SLUG1", 30.1234568, 50.0, 0],
               ["SLUG2", -1.5, 2.5, 1],
               ["SLUG3", 3.0, 4.0, 0]
             ]
           }
  end
end
