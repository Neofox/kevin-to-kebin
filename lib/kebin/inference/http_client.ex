defmodule Kebin.Inference.HttpClient do
  @moduledoc false

  def post_json!(service, path, body) do
    service
    |> request()
    |> Req.post!(url: path, json: body)
    |> Map.fetch!(:body)
  end

  def post_multipart!(service, path, fields) do
    service
    |> request()
    |> Req.post!(url: path, form_multipart: fields)
    |> Map.fetch!(:body)
  end

  defp request(service) do
    headers =
      [{"accept", "application/json"}]
      |> maybe_put_auth(service[:api_key])

    Req.new(
      base_url: service[:base_url],
      headers: headers,
      connect_options: [timeout: service[:connect_timeout] || 15_000],
      receive_timeout: service[:receive_timeout] || 120_000
    )
  end

  defp maybe_put_auth(headers, nil), do: headers
  defp maybe_put_auth(headers, ""), do: headers
  defp maybe_put_auth(headers, api_key), do: [{"authorization", "Bearer #{api_key}"} | headers]
end
