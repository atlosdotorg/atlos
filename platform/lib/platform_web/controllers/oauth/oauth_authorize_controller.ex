defmodule PlatformWeb.OAuthAuthorizeController do
  @moduledoc """
  The OAuth authorization endpoint: a consent screen where a signed-in user
  chooses what level of access to give an MCP client across their projects.

  Problems with a request are shown to the user. Anyone can register a client,
  so redirecting straight back to it with the error (RFC 6749 section 4.1.2.1)
  would let a link to Atlos send people to any website without asking them
  (RFC 9700 section 4.11.2). Instead, if the redirect URI is one the client
  registered, the page links to it.
  """

  use PlatformWeb, :controller

  alias Platform.OAuth
  alias Platform.OAuth.Client
  alias PlatformWeb.MCP

  # Parameters carried from the authorization request through the consent form.
  @request_params ~w(client_id redirect_uri response_type code_challenge code_challenge_method state scope resource)

  def new(conn, params) do
    user = conn.assigns.current_user

    with {:ok, request} <- validate_request(conn, params) do
      render(conn, "new.html",
        title: "Connect #{request.client.client_name} to Atlos",
        request: request,
        request_params: Map.take(params, @request_params),
        memberships: OAuth.accessible_memberships(user),
        offered_scopes: Enum.filter(request.scopes, &(&1 in OAuth.max_scopes(user)))
      )
    end
  end

  def create(conn, %{"decision" => "approve"} = params) do
    user = conn.assigns.current_user

    with {:ok, request} <- validate_request(conn, params),
         {:ok, level_scopes} <- access_level_scopes(conn, params["access"]) do
      scopes =
        request.scopes
        |> Enum.filter(&(&1 in level_scopes))
        |> Enum.filter(&(&1 in OAuth.max_scopes(user)))

      case OAuth.create_authorization_code(
             request.client,
             user,
             scopes,
             request.redirect_uri,
             request.code_challenge
           ) do
        {:ok, code} ->
          Platform.Auditor.log(
            :oauth_client_authorized,
            %{
              client_id: request.client.client_id,
              client_name: request.client.client_name,
              scopes: scopes
            },
            conn
          )

          redirect_to_client(conn, request, %{"code" => code})

        {:error, _} ->
          conn
          |> put_flash(:error, "You need to be a member of a project to connect an agent.")
          |> redirect(
            to: Routes.o_auth_authorize_path(conn, :new, Map.take(params, @request_params))
          )
      end
    end
  end

  def create(conn, params) do
    with {:ok, request} <- validate_request(conn, params) do
      redirect_to_client(conn, request, %{
        "error" => "access_denied",
        "error_description" => "the user denied the request"
      })
    end
  end

  defp access_level_scopes(_conn, "read"), do: {:ok, ["read"]}
  defp access_level_scopes(_conn, "comment"), do: {:ok, ["read", "comment"]}
  defp access_level_scopes(_conn, "edit"), do: {:ok, ["read", "comment", "edit"]}

  defp access_level_scopes(conn, _),
    do: render_error(conn, "Choose what access to give this agent, then try again.")

  defp validate_request(conn, params) do
    if Enum.all?(@request_params, &(is_nil(params[&1]) or is_binary(params[&1]))),
      do: validate_client(conn, params),
      else: render_error(conn, "This agent's request to connect isn't valid.")
  end

  defp validate_client(conn, params) do
    client = OAuth.get_client_by_client_id(params["client_id"])

    redirect_uri =
      case {params["redirect_uri"], client} do
        {nil, %Client{redirect_uris: [only]}} -> only
        {uri, _} -> uri
      end

    cond do
      is_nil(client) ->
        render_error(conn, "This agent isn't registered with Atlos.")

      not Client.redirect_uri_allowed?(client, redirect_uri) ->
        render_error(conn, "This agent's redirect address doesn't match its registration.")

      true ->
        request = %{client: client, redirect_uri: redirect_uri, state: params["state"]}

        with :ok <-
               check(
                 params["response_type"] == "code",
                 "unsupported_response_type",
                 "response_type must be code"
               ),
             :ok <-
               check(
                 is_binary(params["code_challenge"]) and params["code_challenge"] != "",
                 "invalid_request",
                 "code_challenge is required (PKCE)"
               ),
             :ok <-
               check(
                 params["code_challenge_method"] == "S256",
                 "invalid_request",
                 "code_challenge_method must be S256"
               ),
             # An S256 challenge is a SHA-256 hash in unpadded URL-safe base64
             :ok <-
               check(
                 params["code_challenge"] =~ ~r/\A[A-Za-z0-9_-]{43}\z/,
                 "invalid_request",
                 "code_challenge must be a base64url-encoded SHA-256 hash"
               ),
             :ok <-
               check(valid_resource?(params["resource"]), "invalid_target", "unknown resource"),
             {:ok, scopes} <- parse_scope(params["scope"]) do
          {:ok, Map.merge(request, %{scopes: scopes, code_challenge: params["code_challenge"]})}
        else
          {:error, error, description} ->
            render_error(
              conn,
              "This agent's request to connect isn't valid: #{description}.",
              client_url(request, %{"error" => error, "error_description" => description})
            )
        end
    end
  end

  defp check(true, _error, _description), do: :ok
  defp check(_, error, description), do: {:error, error, description}

  defp parse_scope(scope) do
    case OAuth.parse_scope(scope) do
      {:ok, scopes} ->
        {:ok, scopes}

      :error ->
        {:error, "invalid_scope", "supported scopes are: #{Enum.join(OAuth.scopes(), " ")}"}
    end
  end

  # The resource indicator (RFC 8707) is optional; when present it must name
  # the MCP endpoint, since that's the only resource these tokens are for.
  defp valid_resource?(nil), do: true

  defp valid_resource?(resource),
    do: String.trim_trailing(resource, "/") == MCP.Auth.resource_url()

  defp redirect_to_client(conn, request, response_params) do
    conn
    |> redirect(external: client_url(request, response_params))
    |> halt()
  end

  defp client_url(request, response_params) do
    uri = URI.parse(request.redirect_uri)

    query =
      URI.decode_query(uri.query || "")
      |> Map.merge(response_params)
      |> Map.put("iss", PlatformWeb.OAuthController.issuer())
      |> then(fn q -> if request.state, do: Map.put(q, "state", request.state), else: q end)

    URI.to_string(%{uri | query: URI.encode_query(query)})
  end

  defp render_error(conn, message, return_url \\ nil) do
    conn
    |> put_status(:bad_request)
    |> render("error.html", title: "Unable to connect", message: message, return_url: return_url)
    |> halt()
  end
end
