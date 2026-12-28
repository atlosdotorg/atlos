defmodule Platform.Publishing.PublicSite do
  @moduledoc """
  Everything a published site is allowed to know about a project.

  `project`, `page` and `incidents` are the public record. They are plain structs, not
  Ecto schemas, so there is no association to follow back to users, comments or
  updates. Public pages must be rendered from them and nothing else.

  `files`, `header_url` and `left_out` are for the exporter and the owner only.
  `files` says which stored files to copy to which public path, `header_url` is
  where the header image is stored, and `left_out` lists files that can't be
  published safely. None of them may ever be rendered on the site:
  stored file names can be revealing.

  Adding a key to any of these structs publishes something new. The leak tests
  in `test/platform/publishing_test.exs` pin the keys so that it can't happen by
  accident.
  """

  defmodule Project do
    @moduledoc false
    @enforce_keys [:name, :code, :color, :description]
    defstruct @enforce_keys
  end

  defmodule Page do
    @moduledoc false
    # What the owner wrote for the site itself. `intro` is nil if there is no
    # intro page, and otherwise `%{headline: headline, text: text}`.
    # `header_image` is nil or `%{path: public_path, style: :logo | :banner}`.
    @enforce_keys [
      :intro,
      :header_image,
      :corrections_contact,
      :map_provider,
      :map_style_url,
      :published_on
    ]
    defstruct @enforce_keys
  end

  defmodule Incident do
    @moduledoc false
    @enforce_keys [:slug, :display_id, :description, :graphic, :fields, :sources]
    defstruct @enforce_keys
  end

  defmodule Field do
    @moduledoc false
    # `position` is the field's place in the list, the same in every incident
    @enforce_keys [:id, :label, :type, :value, :position]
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
    # `kind` is :image, :video, :audio or :document. `thumbnail` is a path too,
    # and is nil for audio and documents.
    @enforce_keys [:path, :thumbnail, :kind]
    defstruct @enforce_keys
  end

  defmodule FileCopy do
    @moduledoc false
    @enforce_keys [:artifact_id, :file_location, :path, :thumbnail, :kind]
    defstruct @enforce_keys
  end

  @enforce_keys [:project, :page, :incidents, :files, :header_url, :left_out]
  defstruct @enforce_keys
end
