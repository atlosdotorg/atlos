defmodule Platform.GlobalSearch do
  @moduledoc """
  Global search functionality.
  """

  import Ecto.Query, warn: false
  alias Platform.Projects.Project
  alias Platform.Material.Media
  alias Platform.Material.MediaVersion
  alias Platform.Updates.Update
  alias Platform.Accounts.User
  alias Platform.Repo

  alias Platform.Permissions

  use Memoize

  @results_per_type 3

  @doc """
  Search all of Atlos for a given query string for the user.
  """
  defmemo perform_search(query, %User{} = user) when is_binary(query), expires_in: 10000 do
    query_lower_raw = String.trim(query) |> String.downcase()

    query_cleaned =
      String.trim(query)
      |> String.downcase()

    query_only_alphaneumeric = String.replace(query_cleaned, ~r/[^a-zA-Z0-9\s\-]/, "")

    query_websearch =
      query_cleaned |> String.replace(~r/\s+/, " OR ") |> String.replace(~r/[^a-zA-Z0-9\s\-]/, "")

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
        limit: @results_per_type,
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

    media_query =
      from(
        m in Media,
        where:
          fragment("? @@ websearch_to_tsquery('simple', ?)", m.searchable, ^query_websearch) or
            ilike(m.attr_description, ^"%#{query_only_alphaneumeric}%") or
            ilike(m.searchable_text, ^"%#{query_cleaned}%") or
            ilike(m.slug, ^"%#{query_only_alphaneumeric}%"),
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
              m.searchable,
              ^query_websearch
            ),
          desc: m.inserted_at
        ],
        limit: @results_per_type,
        preload: [:project],
        select: %{
          item: m,
          exact_match:
            ilike(m.attr_description, ^"%#{query_only_alphaneumeric}%") or
              ilike(m.slug, ^"%#{query_only_alphaneumeric}%"),
          cd_rank:
            fragment(
              "ts_rank_cd(?, websearch_to_tsquery('simple', ?))",
              m.searchable,
              ^query_websearch
            )
        }
      )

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
        limit: @results_per_type,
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
        limit: @results_per_type,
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
        limit: @results_per_type,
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

    # Run each query in parallel
    [media_version_results, media_results, users_results, projects_results, updates_results] =
      Task.await_many([
        Task.async(fn ->
          fetch_results(media_version_query, query_websearch, MediaVersion)
          |> Enum.filter(fn item -> Permissions.can_view_media_version?(user, item.item) end)
        end),
        Task.async(fn ->
          fetch_results(media_query, query_websearch, Media)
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
          fetch_results(updates_query, query_websearch, Update)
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

  # With no search terms every match ties on rank, so the ranked query sorts
  # everything the user can see just to return the newest few rows. Look only at
  # the newest rows in the table first, which an index makes cheap. If the user
  # can't see enough of those, fall back to the ranked query, which returns the
  # same rows and is fast for users who can see little. Ordering the whole table
  # by recency instead would walk all of it for those users.
  defp fetch_results(query, "", schema) do
    recent =
      case recent_cutoff(schema) do
        nil ->
          []

        cutoff ->
          query
          |> exclude(:order_by)
          |> where([x], x.inserted_at >= ^cutoff)
          |> order_by([x], desc: x.inserted_at)
          |> Repo.all()
      end

    if length(recent) == @results_per_type, do: recent, else: Repo.all(query)
  end

  defp fetch_results(query, _query_websearch, _schema), do: Repo.all(query)

  # When the oldest row in the recent window was inserted, or nil if the table is
  # smaller than the window.
  defp recent_cutoff(schema) do
    window = Application.get_env(:platform, :global_search_recent_window, 10_000)

    Repo.one(
      from(x in schema,
        order_by: [desc: x.inserted_at],
        offset: ^(window - 1),
        limit: 1,
        select: x.inserted_at
      )
    )
  end
end
