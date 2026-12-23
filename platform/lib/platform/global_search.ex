defmodule Platform.GlobalSearch do
  @moduledoc """
  Global search functionality.
  """

  import Ecto.Query, warn: false
  alias Platform.Projects.Project
  alias Platform.Projects.ProjectMembership
  alias Platform.Material.Media
  alias Platform.Material.MediaSearchDocument
  alias Platform.Material.MediaVersion
  alias Platform.Updates.Update
  alias Platform.Accounts.User
  alias Platform.Repo

  alias Platform.Permissions
  alias Platform.Utils

  use Memoize

  @doc """
  Search all of Atlos for a given query string for the user.
  """
  def perform_search(query, %User{} = user) when is_binary(query) do
    # Without any letters or digits there is nothing to search for, so treat it as a blank search.
    query = if String.match?(query, ~r/[\p{L}\p{N}]/u), do: query, else: ""

    _perform_search(query, user.id)
  end

  # Keyed on the user ID because the user struct changes on almost every page view.
  defmemo _perform_search(query, user_id), expires_in: 10000 do
    user = Platform.Accounts.get_user!(user_id)
    query_lower_raw = String.trim(query) |> String.downcase()

    query_cleaned =
      String.trim(query)
      |> String.downcase()

    query_only_alphaneumeric = String.replace(query, ~r/[^a-zA-Z0-9\s\-]/, "")

    query_websearch =
      query_cleaned |> String.replace(~r/\s+/, " OR ") |> String.replace(~r/[^a-zA-Z0-9\s\-]/, "")

    order_for =
      if query_websearch == "", do: recents_order_for(user), else: &Function.identity/1

    media_version_query =
      from(
        mv in MediaVersion,
        where:
          fragment("? @@ websearch_to_tsquery('simple', ?)", mv.searchable, ^query_websearch) or
            ilike(mv.source_url, ^"%#{query_only_alphaneumeric}%") or
            fragment("LOWER(?) = ?", mv.source_url, ^query_lower_raw),
        join: m in assoc(mv, :media),
        join: p in assoc(m, :project),
        join: pm in assoc(p, :memberships),
        on: pm.user_id == ^user.id,
        where: not is_nil(pm),
        order_by: [
          asc:
            fragment(
              "case when ? then 0 else 1 end",
              ilike(mv.source_url, ^"%#{query_only_alphaneumeric}%") or
                fragment("LOWER(?) = ?", mv.source_url, ^query_lower_raw)
            ),
          desc:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              mv.searchable,
              ^query_websearch
            ),
          desc: mv.inserted_at
        ],
        limit: 3,
        preload: [media: [:project]],
        select: %{
          item: mv,
          exact_match:
            ilike(mv.source_url, ^"%#{query_only_alphaneumeric}%") or
              fragment("LOWER(?) = ?", mv.source_url, ^query_lower_raw),
          cd_rank:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              mv.searchable,
              ^query_websearch
            )
        }
      )
      |> order_for.()

    media_query =
      from(
        m in Media,
        join: d in MediaSearchDocument,
        on: d.media_id == m.id,
        where:
          fragment("? @@ websearch_to_tsquery('simple', ?)", d.searchable, ^query_websearch) or
            like(d.body, fragment("lower(?)", ^Utils.contains_pattern(query_cleaned))) or
            (like(d.body, fragment("lower(?)", ^Utils.contains_pattern(query_only_alphaneumeric))) and
               (ilike(m.attr_description, ^"%#{query_only_alphaneumeric}%") or
                  ilike(m.slug, ^"%#{query_only_alphaneumeric}%"))),
        join: p in assoc(m, :project),
        join: pm in assoc(p, :memberships),
        on: pm.user_id == ^user.id,
        where: not is_nil(pm),
        order_by: [
          asc:
            fragment(
              "case when ? then 0 else 1 end",
              ilike(m.attr_description, ^"%#{query_only_alphaneumeric}%") or
                ilike(m.slug, ^"%#{query_only_alphaneumeric}%")
            ),
          desc:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              d.searchable,
              ^query_websearch
            ),
          desc: m.inserted_at
        ],
        limit: 3,
        preload: [:project],
        select: %{
          item: m,
          exact_match:
            ilike(m.attr_description, ^"%#{query_only_alphaneumeric}%") or
              ilike(m.slug, ^"%#{query_only_alphaneumeric}%"),
          cd_rank:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              d.searchable,
              ^query_websearch
            )
        }
      )
      |> order_for.()

    users_query =
      from(
        u in User,
        where:
          u.username != "atlos" and
            (fragment("? @@ websearch_to_tsquery('simple', ?)", u.searchable, ^query_websearch) or
               ilike(u.username, ^"%#{query_only_alphaneumeric}%")),
        order_by: [
          asc:
            fragment(
              "case when ? then 0 else 1 end",
              ilike(u.username, ^"%#{query_only_alphaneumeric}%")
            ),
          desc:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              u.searchable,
              ^query_websearch
            ),
          desc: u.inserted_at
        ],
        limit: 3,
        select: %{
          item: u,
          exact_match: ilike(u.username, ^"%#{query_only_alphaneumeric}%"),
          cd_rank:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              u.searchable,
              ^query_websearch
            )
        }
      )

    projects_query =
      from(
        p in Project,
        where:
          fragment("? @@ websearch_to_tsquery('simple', ?)", p.searchable, ^query_websearch) or
            ilike(p.name, ^"%#{query_only_alphaneumeric}%"),
        join: pm in assoc(p, :memberships),
        on: pm.user_id == ^user.id,
        where: not is_nil(pm),
        order_by: [
          asc:
            fragment(
              "case when ? then 0 else 1 end",
              ilike(p.name, ^"%#{query_only_alphaneumeric}%")
            ),
          desc:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              p.searchable,
              ^query_websearch
            ),
          desc: p.inserted_at
        ],
        limit: 3,
        select: %{
          item: p,
          exact_match: ilike(p.name, ^"%#{query_only_alphaneumeric}%"),
          cd_rank:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              p.searchable,
              ^query_websearch
            )
        }
      )
      |> order_for.()

    updates_query =
      from(
        u in Update,
        where:
          fragment("? @@ websearch_to_tsquery('simple', ?)", u.searchable, ^query_websearch) or
            ilike(u.explanation, ^"%#{query_only_alphaneumeric}%") or
            ilike(u.explanation, ^"%#{query_lower_raw}%"),
        join: m in assoc(u, :media),
        join: p in assoc(m, :project),
        join: pm in assoc(p, :memberships),
        on: pm.user_id == ^user.id,
        where: not is_nil(pm),
        order_by: [
          asc:
            fragment(
              "case when ? then 0 else 1 end",
              ilike(u.explanation, ^"%#{query_only_alphaneumeric}%") or
                ilike(u.explanation, ^"%#{query_lower_raw}%")
            ),
          desc:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              u.searchable,
              ^query_websearch
            ),
          desc: u.inserted_at
        ],
        limit: 3,
        select: %{
          item: u,
          exact_match:
            ilike(u.explanation, ^"%#{query_only_alphaneumeric}%") or
              ilike(u.explanation, ^"%#{query_lower_raw}%"),
          cd_rank:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              u.searchable,
              ^query_websearch
            )
        }
      )
      |> Platform.Updates.preload_fields()
      |> order_for.()

    # Run each query in parallel
    [media_version_results, media_results, users_results, projects_results, updates_results] =
      Task.await_many([
        Task.async(fn ->
          Repo.all(media_version_query)
          |> Enum.filter(fn item -> Permissions.can_view_media_version?(user, item.item) end)
        end),
        Task.async(fn ->
          Repo.all(media_query)
          |> Enum.filter(fn item -> Permissions.can_view_media?(user, item.item) end)
        end),
        Task.async(fn ->
          if String.length(query_websearch) < 3 do
            []
          else
            Repo.all(users_query)
          end
        end),
        Task.async(fn ->
          Repo.all(projects_query)
          |> Enum.filter(fn item -> Permissions.can_view_project?(user, item.item) end)
        end),
        Task.async(fn ->
          Repo.all(updates_query)
          |> Enum.filter(fn item -> Permissions.can_view_update?(user, item.item) end)
        end)
      ])

    %{
      media_versions: media_version_results,
      media: media_results,
      users: users_results,
      projects: projects_results,
      updates: updates_results
    }
  end

  # The search box runs a blank search whenever it's opened. With no search terms, every matching row
  # is an "exact match" of rank zero, so the ranked order is just recency, which Postgres can compute
  # without ranking every row. Returns a function that orders a search query accordingly.
  defp recents_order_for(%User{} = user) do
    accessible_media =
      from(pm in ProjectMembership,
        join: m in Media,
        on: m.project_id == pm.project_id,
        where: pm.user_id == ^user.id
      )

    if Repo.exists?(accessible_media |> offset(5000)) do
      # Walk the index on `inserted_at` from the newest row until we've found enough of the user's.
      fn query ->
        query |> exclude(:order_by) |> order_by([x], desc: x.inserted_at, desc: x.id)
      end
    else
      # For users with little data, that walk could cover the entire table. Ordering by an expression
      # rules out the index, so Postgres instead finds and sorts just the rows the user can access.
      fn query ->
        query
        |> exclude(:order_by)
        |> order_by([x], desc: fragment("? + interval '0'", x.inserted_at), desc: x.id)
      end
    end
  end
end
