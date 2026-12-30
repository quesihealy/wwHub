defmodule WwHub.Geo do
  @moduledoc """
  Distance math and place-name lookup for the "near me" filter.
  """

  @earth_radius_miles 3958.8
  @geocode_url "https://geocoding-api.open-meteo.com/v1/search"

  @doc "Great-circle (straight-line) distance in miles between two `{lat, lon}` points."
  def distance_miles({lat1, lon1}, {lat2, lon2}) do
    dlat = deg_to_rad(lat2 - lat1)
    dlon = deg_to_rad(lon2 - lon1)

    a =
      :math.pow(:math.sin(dlat / 2), 2) +
        :math.cos(deg_to_rad(lat1)) * :math.cos(deg_to_rad(lat2)) *
          :math.pow(:math.sin(dlon / 2), 2)

    2 * @earth_radius_miles * :math.asin(:math.sqrt(a))
  end

  defp deg_to_rad(deg), do: deg * :math.pi() / 180

  @doc """
  Looks up a US town or ZIP code via Open-Meteo's geocoder.

  Returns `{:ok, %{lat:, lon:, label:}}` or `{:error, message}`.
  """
  def geocode(query) do
    params = [name: String.trim(query), count: 1, countryCode: "US", language: "en"]

    case Req.get(@geocode_url,
           params: params,
           retry: :transient,
           retry_delay: &WwHub.retry_delay/1
         ) do
      {:ok, %{status: 200, body: %{"results" => [place | _]}}} ->
        {:ok,
         %{
           lat: place["latitude"],
           lon: place["longitude"],
           label: Enum.join(Enum.reject([place["name"], place["admin1"]], &is_nil/1), ", ")
         }}

      {:ok, %{status: 200}} ->
        {:error, "Couldn't find “#{String.trim(query)}”"}

      {:ok, %{status: status}} ->
        {:error, "Location lookup failed (HTTP #{status})"}

      {:error, exception} ->
        {:error, Exception.message(exception)}
    end
  end
end
