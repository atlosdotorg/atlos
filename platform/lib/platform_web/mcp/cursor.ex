defmodule PlatformWeb.MCP.Cursor do
  @moduledoc """
  Opaque pagination cursors for MCP tools.

  Uses the same scheme as the v2 API: the underlying Quarto cursor is signed
  with a salt specific to the connection (see `PlatformWeb.MCP.Context`), so
  cursors can't be used by other connections. They expire after 24 hours.
  """

  @max_age 86400

  def sign(nil, _salt), do: nil

  def sign(value, salt) do
    Phoenix.Token.sign(PlatformWeb.Endpoint, salt, Jason.encode!(value))
  end

  def extract(nil, _salt), do: {:ok, nil}

  def extract(value, salt) do
    with {:ok, encoded_value} <-
           Phoenix.Token.verify(PlatformWeb.Endpoint, salt, value, max_age: @max_age),
         {:ok, decoded_value} <- Jason.decode(encoded_value) do
      {:ok, decoded_value}
    else
      _ -> {:error, "invalid or expired cursor; restart pagination from the beginning"}
    end
  end
end
