defmodule Platform.Repo.Migrations.KeepSearchIndexesUpToDate do
  use Ecto.Migration

  # By default, Postgres appends new entries for a GIN index to an unsorted list (of up to 4 MB), and
  # only adds them to the index itself once the list is full or the table is vacuumed. Every search
  # has to read the whole list. For our search documents, this could take far longer than the rest of
  # the search, and made the indexes look so expensive that Postgres sometimes didn't use them.
  #
  # Updating the index immediately makes edits very slightly slower, but searches fast at all times.
  @disable_ddl_transaction true

  @indexes ~w(
    media_search_documents_searchable_index
    media_search_documents_body_index
    updates_searchable_index
    media_versions_searchable_index
    notifications_searchable_index
    projects_searchable_index
    users_searchable_index
  )

  def up do
    for index <- existing_indexes() do
      # This only blocks other changes to the index's settings, not reads or writes
      execute("ALTER INDEX #{index} SET (fastupdate = off)")
      execute("SELECT gin_clean_pending_list('#{index}'::regclass)")
    end
  end

  def down do
    for index <- existing_indexes(), do: execute("ALTER INDEX #{index} RESET (fastupdate)")
  end

  # The trigram index doesn't exist if the `pg_trgm` extension is unavailable
  defp existing_indexes do
    %{rows: rows} =
      repo().query!(
        """
        SELECT c.relname FROM pg_class c JOIN pg_am a ON a.oid = c.relam
        WHERE c.relname = ANY($1) AND a.amname = 'gin' AND pg_table_is_visible(c.oid)
        """,
        [@indexes]
      )

    List.flatten(rows)
  end
end
