defmodule PlatformWeb.APIAuth do
  import Plug.Conn
  use PlatformWeb, :controller

  alias Platform.API

  def check_api_token(conn, _opts) do
    with ["Bearer " <> provided] <- get_req_header(conn, "authorization"),
         %API.APIToken{is_active: true} = token <- API.get_api_token_by_value(provided),
         {:ok, token} <- API.mark_api_token_used(token) do
      conn |> assign(:token, token)
    else
      _ ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "invalid token or token not found"})
        |> halt()
    end
  end

  def require_legacy_token(conn, _opts) do
    if conn.assigns.token.is_legacy do
      conn
    else
      conn
      |> put_status(:unauthorized)
      |> json(%{error: "invalid token or token not found"})
      |> halt()
    end
  end

  def require_v2_token(conn, _opts) do
    if not conn.assigns.token.is_legacy do
      conn
    else
      conn
      |> put_status(:unauthorized)
      |> json(%{error: "invalid token or token not found"})
      |> halt()
    end
  end
end
