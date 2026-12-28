defmodule Platform.Publishing.PublicSite do
  @moduledoc """
  Everything a published site is allowed to know about a project.

  `project` and `incidents` are the public record. They are plain structs, not
  Ecto schemas, so there is no association to follow back to users, comments or
  updates. Public pages must be rendered from them and nothing else.

  `files` is for the exporter only. It says which stored files to copy to which
  public path, and must never be rendered: stored file names can be revealing.

  Adding a key to any of these structs publishes something new. The leak tests
  in `test/platform/publishing_test.exs` pin the keys so that it can't happen by
  accident.
  """

  defmodule Project do
    @moduledoc false
    @enforce_keys [:name, :code, :color, :description]
    defstruct @enforce_keys
  end

  defmodule Incident do
    @moduledoc false
    @enforce_keys [:slug, :display_id, :description, :graphic, :fields, :sources]
    defstruct @enforce_keys
  end

  defmodule Field do
    @moduledoc false
    @enforce_keys [:id, :label, :type, :value]
    defstruct @enforce_keys
  end

  defmodule Source do
    @moduledoc false
    # `number` counts published sources only. Atlos's own numbering would show
    # gaps where media has been removed.
    @enforce_keys [:number, :url, :files]
    defstruct @enforce_keys
  end

  defmodule File do
    @moduledoc false
    @enforce_keys [:path, :mime_type]
    defstruct @enforce_keys
  end

  defmodule FileCopy do
    @moduledoc false
    @enforce_keys [:artifact_id, :file_location, :path]
    defstruct @enforce_keys
  end

  @enforce_keys [:project, :incidents, :files]
  defstruct @enforce_keys
end
