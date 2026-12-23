defmodule Platform.OAuth do
  @moduledoc """
  OAuth 2.1 authorization server for the MCP endpoint.

  Users authorize an MCP client (registered through dynamic client
  registration) to act as them, across every project they belong to. The
  resulting access token carries a set of scopes — `read`, `comment`, and
  `edit`, mirroring API token permissions — and in each project these are
  further limited by the user's current role there, so a token never grants
  more than the user could do in the web app.

  All clients are public clients: there are no client secrets, and the
  authorization code flow requires PKCE (S256). Codes and tokens are stored
  only as SHA-256 hashes.
  """

  import Ecto.Query, warn: false

  alias Platform.Accounts
  alias Platform.Accounts.User
  alias Platform.OAuth.AuthorizationCode
  alias Platform.OAuth.Client
  alias Platform.OAuth.Grant
  alias Platform.OAuth.UsedRefreshToken
  alias Platform.Projects
  alias Platform.Repo

  @scopes ["read", "comment", "edit"]

  @code_ttl_seconds 10 * 60
  @access_token_ttl_seconds 60 * 60
  @refresh_token_ttl_seconds 30 * 24 * 60 * 60

  # How long a client may repeat a refresh whose response it didn't receive
  @refresh_retry_seconds 30

  @access_token_prefix "atlos_oat_"
  @refresh_token_prefix "atlos_ort_"

  def scopes, do: @scopes
  def access_token_ttl_seconds, do: @access_token_ttl_seconds

  def random_token do
    :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
  end

  defp hash_token(token), do: :crypto.hash(:sha256, token)

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  @doc """
  Whether a bearer token looks like an OAuth access token (as opposed to a
  project API token).
  """
  def access_token?(token),
    do: is_binary(token) and String.starts_with?(token, @access_token_prefix)

  ## Scopes and roles

  @doc """
  The scopes a member with the given role may use in that project. Data-only
  viewers can read but not comment; like in the web app, the activity feed
  is hidden from them (see `Platform.Permissions.can_view_update?/2`).
  """
  def scopes_for_role(role) when role in [:owner, :manager, :editor], do: @scopes
  def scopes_for_role(:viewer), do: ["read", "comment"]
  def scopes_for_role(:data_only_viewer), do: ["read"]
  def scopes_for_role(_), do: []

  @doc """
  Parse a space-delimited OAuth scope string. A missing or blank scope means
  every scope. Returns `{:ok, scopes}` (always including `read`) or `:error`
  if any scope is unknown.
  """
  def parse_scope(nil), do: {:ok, @scopes}

  def parse_scope(scope) when is_binary(scope) do
    requested = String.split(scope, " ", trim: true)

    cond do
      requested == [] -> {:ok, @scopes}
      Enum.all?(requested, &(&1 in @scopes)) -> {:ok, normalize_scopes(["read" | requested])}
      true -> :error
    end
  end

  def parse_scope(_), do: :error

  @doc """
  The granted scopes that apply in a project where the user has `role`.
  """
  def scopes_in_project(granted_scopes, role),
    do: Enum.filter(granted_scopes, &(&1 in scopes_for_role(role)))

  defp normalize_scopes(scopes), do: Enum.filter(@scopes, &(&1 in scopes))

  @doc """
  The project memberships an authorized client can use (every membership,
  in active or archived projects), sorted by project name.
  """
  def accessible_memberships(%User{} = user) do
    Projects.get_users_project_memberships(user)
    |> Enum.filter(&(scopes_for_role(&1.role) != []))
    |> Enum.sort_by(&String.downcase(&1.project.name))
  end

  @doc """
  The most a client could be allowed to do in any of the user's projects:
  the union of the scopes their roles allow.
  """
  def max_scopes(%User{} = user) do
    accessible_memberships(user)
    |> Enum.flat_map(&scopes_for_role(&1.role))
    |> normalize_scopes()
  end

  @doc """
  Whether the user may currently use OAuth access at all (mirrors the checks
  in `PlatformWeb.UserAuth.require_authenticated_user/2`).
  """
  def user_can_use_oauth?(%User{} = user) do
    not Accounts.is_suspended(user) and
      (Accounts.is_admin(user) or Platform.Security.get_security_mode_state() != :no_access)
  end

  ## Clients

  def register_client(attrs) do
    %Client{}
    |> Client.registration_changeset(attrs)
    |> Repo.insert()
  end

  def get_client_by_client_id(client_id) when is_binary(client_id) do
    Repo.get_by(Client, client_id: client_id)
  end

  def get_client_by_client_id(_), do: nil

  ## Authorization codes

  @doc """
  Issue an authorization code after the user approves a client. The scopes
  must be ones at least one of the user's roles allows. Returns the plaintext
  code, which is shown to the client exactly once.
  """
  def create_authorization_code(
        %Client{} = client,
        %User{} = user,
        scopes,
        redirect_uri,
        code_challenge
      ) do
    cond do
      "read" not in scopes or not Enum.all?(scopes, &(&1 in max_scopes(user))) ->
        {:error, :invalid_scope}

      not Client.redirect_uri_allowed?(client, redirect_uri) ->
        {:error, :invalid_redirect_uri}

      true ->
        code = random_token()

        {:ok, _} =
          %AuthorizationCode{
            code_hash: hash_token(code),
            client_id: client.id,
            user_id: user.id,
            scopes: normalize_scopes(scopes),
            redirect_uri: redirect_uri,
            code_challenge: code_challenge,
            expires_at: DateTime.add(now(), @code_ttl_seconds, :second)
          }
          |> Repo.insert()

        {:ok, code}
    end
  end

  @doc """
  Exchange an authorization code for tokens (the `authorization_code` grant).
  Returns `{:ok, tokens}` or `{:error, oauth_error_code, description}`.

  A code can be used once. If it is presented again, every grant issued from
  it is revoked, as the code has likely leaked (OAuth 2.1 section 4.1.3).

  Clients may leave out the redirect URI, as OAuth 2.1 does; PKCE already ties
  the code to whoever requested it.
  """
  def exchange_authorization_code(client_id, code, redirect_uri, code_verifier) do
    # In one transaction, so that anything revoking access at the same time
    # waits for the grant to exist and then revokes it. Errors are returned
    # rather than rolled back, so a failed attempt still uses up the code.
    {:ok, result} =
      Repo.transaction(fn ->
        do_exchange_authorization_code(client_id, code, redirect_uri, code_verifier)
      end)

    result
  end

  defp do_exchange_authorization_code(client_id, code, redirect_uri, code_verifier) do
    with %Client{} = client <- get_client_by_client_id(client_id) || {:error, :invalid_client},
         true <- is_binary(code) || {:error, :invalid_grant},
         %AuthorizationCode{} = auth_code <-
           Repo.get_by(AuthorizationCode, code_hash: hash_token(code)) || {:error, :invalid_grant},
         true <- auth_code.client_id == client.id || {:error, :invalid_grant},
         :ok <- consume_code(auth_code),
         true <- DateTime.compare(auth_code.expires_at, now()) == :gt || {:error, :invalid_grant},
         true <- redirect_uri in [nil, auth_code.redirect_uri] || {:error, :invalid_grant},
         true <- pkce_valid?(auth_code.code_challenge, code_verifier) || {:error, :invalid_grant} do
      issue_grant(auth_code)
    else
      {:error, :invalid_client} ->
        {:error, "invalid_client", "unknown client_id"}

      {:error, :code_reused} ->
        {:error, "invalid_grant", "authorization code has already been used"}

      {:error, :invalid_grant} ->
        {:error, "invalid_grant", "invalid, expired, or mismatched authorization code"}
    end
  end

  defp consume_code(%AuthorizationCode{} = auth_code) do
    {count, _} =
      from(c in AuthorizationCode, where: c.id == ^auth_code.id and is_nil(c.used_at))
      |> Repo.update_all(set: [used_at: now()])

    if count == 1 do
      :ok
    else
      from(g in Grant, where: g.authorization_code_id == ^auth_code.id and is_nil(g.revoked_at))
      |> Repo.update_all(set: [revoked_at: now()])

      {:error, :code_reused}
    end
  end

  defp pkce_valid?(challenge, verifier) when is_binary(challenge) and is_binary(verifier) do
    String.length(verifier) in 43..128 and
      Plug.Crypto.secure_compare(
        :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false),
        challenge
      )
  end

  defp pkce_valid?(_, _), do: false

  defp issue_grant(%AuthorizationCode{} = auth_code) do
    access_token = @access_token_prefix <> random_token()
    refresh_token = @refresh_token_prefix <> random_token()
    issued_at = now()

    {:ok, grant} =
      %Grant{
        access_token_hash: hash_token(access_token),
        refresh_token_hash: hash_token(refresh_token),
        client_id: auth_code.client_id,
        user_id: auth_code.user_id,
        authorization_code_id: auth_code.id,
        scopes: auth_code.scopes,
        access_token_expires_at: DateTime.add(issued_at, @access_token_ttl_seconds, :second),
        refresh_token_expires_at: DateTime.add(issued_at, @refresh_token_ttl_seconds, :second)
      }
      |> Repo.insert()

    {:ok, token_response(grant, access_token, refresh_token)}
  end

  defp token_response(%Grant{} = grant, access_token, refresh_token) do
    %{
      access_token: access_token,
      token_type: "Bearer",
      expires_in: max(DateTime.diff(grant.access_token_expires_at, now()), 0),
      refresh_token: refresh_token,
      scope: Enum.join(grant.scopes, " ")
    }
  end

  @doc """
  Exchange a refresh token for a new access token and refresh token (the
  `refresh_token` grant). Both tokens are rotated; the old ones stop working.
  A client may ask for a subset of the originally granted scopes.

  If a refresh token is used again, either the client or someone else holds a
  stolen copy, and there's no telling which, so the whole grant is revoked
  (OAuth 2.1 section 4.3.1). The exception is a client repeating its latest
  refresh within #{@refresh_retry_seconds} seconds, such as when the response
  got lost: it gets the same new tokens again.
  """
  def refresh(client_id, refresh_token, scope \\ nil) do
    with %Client{} = client <- get_client_by_client_id(client_id) || {:error, :invalid_client},
         true <- is_binary(refresh_token) || {:error, :invalid_grant},
         {:ok, tokens} <- rotate_or_retry(client, refresh_token, scope) do
      {:ok, tokens}
    else
      {:error, :invalid_client} -> {:error, "invalid_client", "unknown client_id"}
      {:error, :invalid_scope} -> {:error, "invalid_scope", "scope exceeds the original grant"}
      _ -> {:error, "invalid_grant", "invalid, expired, or revoked refresh token"}
    end
  end

  defp rotate_or_retry(%Client{} = client, refresh_token, scope) do
    case Repo.get_by(Grant, refresh_token_hash: hash_token(refresh_token), client_id: client.id) do
      nil ->
        handle_used_refresh_token(client, refresh_token, scope)

      grant ->
        with :ok <- check_refreshable(grant),
             {:ok, scopes} <- refreshed_scopes(grant, scope) do
          case rotate(grant, refresh_token, scopes) do
            {:ok, tokens} -> {:ok, tokens}
            # Another request used the token (or revoked the grant) in the meantime
            {:error, :stale} -> handle_used_refresh_token(client, refresh_token, scope)
          end
        end
    end
  end

  defp rotate(%Grant{} = grant, refresh_token, scopes) do
    {access_token, new_refresh_token} = successor_tokens(refresh_token)
    issued_at = now()

    Repo.transaction(fn ->
      from(g in Grant,
        where:
          g.id == ^grant.id and g.refresh_token_hash == ^hash_token(refresh_token) and
            is_nil(g.revoked_at),
        select: g
      )
      |> Repo.update_all(
        set: [
          access_token_hash: hash_token(access_token),
          refresh_token_hash: hash_token(new_refresh_token),
          scopes: scopes,
          access_token_expires_at: DateTime.add(issued_at, @access_token_ttl_seconds, :second),
          refresh_token_expires_at: DateTime.add(issued_at, @refresh_token_ttl_seconds, :second),
          updated_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
        ]
      )
      |> case do
        {1, [grant]} ->
          Repo.insert!(%UsedRefreshToken{
            token_hash: hash_token(refresh_token),
            grant_id: grant.id,
            used_at: issued_at
          })

          token_response(grant, access_token, new_refresh_token)

        _ ->
          Repo.rollback(:stale)
      end
    end)
  end

  defp handle_used_refresh_token(%Client{} = client, refresh_token, scope) do
    used =
      from(u in UsedRefreshToken,
        join: g in assoc(u, :grant),
        where: u.token_hash == ^hash_token(refresh_token) and g.client_id == ^client.id,
        preload: [grant: g]
      )
      |> Repo.one()

    with %UsedRefreshToken{grant: grant} <- used || {:error, :invalid_grant},
         :ok <- check_refreshable(grant) do
      {access_token, new_refresh_token} = successor_tokens(refresh_token)

      if DateTime.diff(now(), used.used_at) <= @refresh_retry_seconds and
           grant.refresh_token_hash == hash_token(new_refresh_token) do
        with {:ok, _} <- refreshed_scopes(grant, scope),
             do: {:ok, token_response(grant, access_token, new_refresh_token)}
      else
        revoke_reused_grant(grant, client)
        {:error, :invalid_grant}
      end
    end
  end

  defp revoke_reused_grant(%Grant{} = grant, %Client{} = client) do
    from(g in Grant, where: g.id == ^grant.id and is_nil(g.revoked_at))
    |> Repo.update_all(set: [revoked_at: now()])

    Platform.Auditor.log(:oauth_refresh_token_reused, %{
      grant_id: grant.id,
      user_id: grant.user_id,
      client_name: client.client_name
    })
  end

  defp check_refreshable(%Grant{} = grant) do
    if is_nil(grant.revoked_at) and
         DateTime.compare(grant.refresh_token_expires_at, now()) == :gt,
       do: :ok,
       else: {:error, :invalid_grant}
  end

  # The tokens that a refresh token is exchanged for. They're derived from it
  # with a server-side secret, so that a retried refresh can be given the same
  # tokens again even though only their hashes are stored.
  defp successor_tokens(refresh_token) do
    derive = fn purpose ->
      :crypto.mac(
        :hmac,
        :sha256,
        PlatformWeb.Endpoint.config(:secret_key_base),
        "oauth refresh #{purpose}:" <> refresh_token
      )
      |> Base.url_encode64(padding: false)
    end

    {@access_token_prefix <> derive.("access"), @refresh_token_prefix <> derive.("refresh")}
  end

  defp refreshed_scopes(%Grant{scopes: granted}, nil), do: {:ok, granted}

  defp refreshed_scopes(%Grant{scopes: granted}, scope) do
    case parse_scope(scope) do
      {:ok, requested} ->
        if Enum.all?(requested, &(&1 in granted)),
          do: {:ok, requested},
          else: {:error, :invalid_scope}

      :error ->
        {:error, :invalid_scope}
    end
  end

  @doc """
  Revoke the grant that an access or refresh token belongs to (RFC 7009),
  including a refresh token that has since been replaced. Unknown tokens are
  ignored, as the RFC requires.
  """
  def revoke_token(token) when is_binary(token) do
    hash = hash_token(token)

    from(g in Grant,
      where:
        (g.access_token_hash == ^hash or g.refresh_token_hash == ^hash) and is_nil(g.revoked_at)
    )
    |> Repo.update_all(set: [revoked_at: now()])

    # After the update above, to catch a token that is replaced in the meantime
    from(g in Grant,
      join: u in UsedRefreshToken,
      on: u.grant_id == g.id,
      where: u.token_hash == ^hash and is_nil(g.revoked_at)
    )
    |> Repo.update_all(set: [revoked_at: now()])

    :ok
  end

  def revoke_token(_), do: :ok

  ## Using access tokens

  @doc """
  Look up the grant for an access token, if the token is valid: unexpired,
  unrevoked, and belonging to a user who can still use OAuth. Returns
  `{:ok, grant, scopes}`, where `scopes` are the granted scopes limited to
  what the user's current roles allow in at least one project, or `:error`.
  `read` is always kept, so a user who has left every project can still list
  (no) projects rather than see no tools at all. Each project's own limit is
  applied per request.
  """
  def authenticate_access_token(token) when is_binary(token) do
    with %Grant{} = grant <-
           Repo.get_by(Grant, access_token_hash: hash_token(token))
           |> Repo.preload([:user, :client]),
         true <- is_nil(grant.revoked_at),
         true <- DateTime.compare(grant.access_token_expires_at, now()) == :gt,
         true <- user_can_use_oauth?(grant.user) do
      touch_grant(grant)
      {:ok, grant, Enum.filter(grant.scopes, &(&1 == "read" or &1 in max_scopes(grant.user)))}
    else
      _ -> :error
    end
  end

  def authenticate_access_token(_), do: :error

  # Record that the grant was used, at most once a minute to avoid a write on
  # every request.
  defp touch_grant(%Grant{last_used_at: last_used_at} = grant) do
    if is_nil(last_used_at) or DateTime.diff(now(), last_used_at) >= 60 do
      from(g in Grant, where: g.id == ^grant.id)
      |> Repo.update_all(set: [last_used_at: now()])
    end
  end

  ## Managing grants

  @doc """
  The user's active (unrevoked, unexpired) grants, most recently created first.
  """
  def list_active_grants(%User{} = user) do
    from(g in Grant,
      where:
        g.user_id == ^user.id and is_nil(g.revoked_at) and
          g.refresh_token_expires_at > ^now(),
      order_by: [desc: g.inserted_at],
      preload: [:client]
    )
    |> Repo.all()
  end

  @doc """
  Revoke one of the user's grants. Users can only revoke their own grants.
  """
  def revoke_user_grant(%User{} = user, grant_id) do
    case Ecto.UUID.cast(grant_id) do
      {:ok, id} ->
        {count, _} =
          from(g in Grant, where: g.id == ^id and g.user_id == ^user.id and is_nil(g.revoked_at))
          |> Repo.update_all(set: [revoked_at: now()])

        if count == 1, do: :ok, else: {:error, :not_found}

      :error ->
        {:error, :not_found}
    end
  end

  @doc """
  Revoke all of the user's grants, along with any authorization codes that
  haven't been exchanged yet.
  """
  def revoke_all(%User{id: user_id}) do
    revoke_all_matching(
      from(c in AuthorizationCode, where: c.user_id == ^user_id),
      from(g in Grant, where: g.user_id == ^user_id)
    )
  end

  @doc """
  Like `revoke_all/1`, but for every user.
  """
  def revoke_all(), do: revoke_all_matching(AuthorizationCode, Grant)

  defp revoke_all_matching(codes, grants) do
    from(c in codes, where: is_nil(c.used_at)) |> Repo.update_all(set: [used_at: now()])
    from(g in grants, where: is_nil(g.revoked_at)) |> Repo.update_all(set: [revoked_at: now()])
    :ok
  end
end
