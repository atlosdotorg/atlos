defmodule Platform.ProjectAttributesTest do
  use Platform.DataCase, async: true

  alias Platform.Material
  alias Platform.Material.Attribute
  alias Platform.Projects
  alias Platform.Projects.ProjectAttribute

  import Platform.ProjectsFixtures
  import Platform.MaterialFixtures

  @max ProjectAttribute.max_options()

  # Adds a user-defined-options multi-select ("License Plates") to the project and
  # returns {project, attribute_id}.
  defp project_with_open_attribute(opts \\ []) do
    project = project_fixture()

    {:ok, project} =
      Projects.update_project(project, %{
        "attributes" => %{
          "0" => %{
            "name" => "License Plates",
            "type" => "multi_select",
            "options_json" => Jason.encode!(Keyword.get(opts, :options, [])),
            "allow_user_defined_options" => "true"
          }
        }
      })

    attr = project.attributes |> Enum.find(&(&1.name == "License Plates"))
    {project, attr.id}
  end

  describe "ProjectAttribute changeset" do
    test "allows a multi-select with no predefined options when user-defined options are on" do
      changeset =
        ProjectAttribute.changeset(%ProjectAttribute{}, %{
          "name" => "License Plates",
          "type" => "multi_select",
          "options_json" => "[]",
          "allow_user_defined_options" => "true"
        })

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :allow_user_defined_options) == true
      assert Ecto.Changeset.get_field(changeset, :options) == []
    end

    test "still refuses to let a closed multi-select have its options cleared" do
      changeset =
        ProjectAttribute.changeset(
          %ProjectAttribute{name: "Impact", type: :multi_select, options: ["Structure"]},
          %{"options_json" => "[]"}
        )

      refute changeset.valid?
      assert %{options: _} = errors_on(changeset)
    end

    test "lets an open multi-select have its options cleared" do
      changeset =
        ProjectAttribute.changeset(
          %ProjectAttribute{
            name: "License Plates",
            type: :multi_select,
            options: ["AB-123-CD"],
            allow_user_defined_options: true
          },
          %{"options_json" => "[]"}
        )

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :options) == []
    end

    test "predefined options and user-defined options can coexist" do
      changeset =
        ProjectAttribute.changeset(%ProjectAttribute{}, %{
          "name" => "License Plates",
          "type" => "multi_select",
          "options_json" => Jason.encode!(["AB-123-CD"]),
          "allow_user_defined_options" => "true"
        })

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :options) == ["AB-123-CD"]
    end

    test "forces the flag off for types that don't support it" do
      for type <- ["select", "text", "date"] do
        changeset =
          ProjectAttribute.changeset(%ProjectAttribute{}, %{
            "name" => "Something",
            "type" => type,
            "options_json" => Jason.encode!(["A"]),
            "allow_user_defined_options" => "true"
          })

        assert changeset.valid?, "expected #{type} to be valid"

        assert Ecto.Changeset.get_field(changeset, :allow_user_defined_options) == false,
               "expected #{type} to have user-defined options forced off"
      end
    end

    test "to_attribute/1 carries the flag through to the core Attribute" do
      attr = %ProjectAttribute{
        id: Ecto.UUID.generate(),
        name: "License Plates",
        type: :multi_select,
        options: [],
        allow_user_defined_options: true
      }

      converted = ProjectAttribute.to_attribute(attr)

      assert converted.allow_user_defined_options == true
      assert Attribute.allow_user_defined_options(converted) == true
    end

    test "to_attribute/1 leaves ordinary multi-selects closed" do
      attr = %ProjectAttribute{
        id: Ecto.UUID.generate(),
        name: "Impact",
        type: :multi_select,
        options: ["Structure"]
      }

      assert Attribute.allow_user_defined_options(ProjectAttribute.to_attribute(attr)) == false
    end
  end

  describe "validation of media values" do
    test "accepts values outside the option list, and rejects them when the flag is off" do
      {project, attr_id} = project_with_open_attribute(options: ["KNOWN-1"])
      media = media_fixture(%{project_id: project.id})
      attribute = Attribute.get_attribute(attr_id, project: project)

      {:ok, media} =
        Material.update_media_attribute(media, attribute, %{
          "project_attributes" => %{"0" => %{"id" => attr_id, "value" => ["BRAND-NEW-PLATE"]}}
        })

      assert (media.project_attributes |> Enum.find(&(&1.id == attr_id))).value == [
               "BRAND-NEW-PLATE"
             ]

      # With the flag off, the same value is rejected.
      closed = %{attribute | allow_user_defined_options: false, options: ["KNOWN-1"]}

      {:error, changeset} =
        Material.update_media_attribute(media, closed, %{
          "project_attributes" => %{"0" => %{"id" => attr_id, "value" => ["ANOTHER-NEW-PLATE"]}}
        })

      refute changeset.valid?
    end
  end

  describe "get_values_of_attribute/2 for project attributes" do
    test "returns the distinct values in use, scoped to the given projects" do
      {project, attr_id} = project_with_open_attribute()
      attribute = Attribute.get_attribute(attr_id, project: project)

      for value <- [["AB-123-CD", "XY-999-ZZ"], ["AB-123-CD"]] do
        media = media_fixture(%{project_id: project.id})
        {:ok, _} = Material.update_media_attribute_internal(media, attribute, value)
      end

      values = Material.get_values_of_attribute(attribute, projects: [project])

      assert Enum.sort(values) == ["AB-123-CD", "XY-999-ZZ"]
    end

    test "does not leak values from other projects when scoped" do
      {project_a, attr_a} = project_with_open_attribute()
      attribute_a = Attribute.get_attribute(attr_a, project: project_a)

      media = media_fixture(%{project_id: project_a.id})

      {:ok, _} = Material.update_media_attribute_internal(media, attribute_a, ["ONLY-IN-A"])

      # A different project, with its own attribute, sees nothing from project A.
      project_b = project_fixture(%{code: "code2"})

      {:ok, project_b} =
        Projects.update_project(project_b, %{
          "attributes" => %{
            "0" => %{
              "name" => "License Plates",
              "type" => "multi_select",
              "options_json" => "[]",
              "allow_user_defined_options" => "true"
            }
          }
        })

      attr_b = (project_b.attributes |> Enum.find(&(&1.name == "License Plates"))).id
      attribute_b = Attribute.get_attribute(attr_b, project: project_b)

      assert Material.get_values_of_attribute(attribute_b, projects: [project_b]) == []
      assert Material.get_values_of_attribute(attribute_a, projects: [project_a]) == ["ONLY-IN-A"]
    end

    test "returns an empty list when nothing is in use" do
      {project, attr_id} = project_with_open_attribute()
      attribute = Attribute.get_attribute(attr_id, project: project)

      assert Material.get_values_of_attribute(attribute, projects: [project]) == []
    end

    test "ignores values that aren't arrays instead of raising" do
      project = project_fixture()

      {:ok, project} =
        Projects.update_project(project, %{
          "attributes" => %{
            "0" => %{
              "name" => "License Plates",
              "type" => "multi_select",
              "options_json" => "[]",
              "allow_user_defined_options" => "true"
            },
            "1" => %{
              "name" => "Notes",
              "type" => "text"
            }
          }
        })

      plates = project.attributes |> Enum.find(&(&1.name == "License Plates"))
      notes = project.attributes |> Enum.find(&(&1.name == "Notes"))

      media = media_fixture(%{project_id: project.id})
      notes_attribute = Attribute.get_attribute(notes.id, project: project)

      {:ok, _} =
        Material.update_media_attribute_internal(media, notes_attribute, "a scalar string")

      plates_attribute = Attribute.get_attribute(plates.id, project: project)

      # The scalar-valued text attribute must not break the plate lookup.
      assert Material.get_values_of_attribute(plates_attribute, projects: [project]) == []
    end
  end

  describe "stored vocabulary" do
    defp vocabulary(project_id, attr_id) do
      Projects.get_project!(project_id).attributes
      |> Enum.find(&(&1.id == attr_id))
      |> Map.get(:options)
    end

    test "a newly entered value is persisted into the attribute's options" do
      {project, attr_id} = project_with_open_attribute()
      attribute = Attribute.get_attribute(attr_id, project: project)
      media = media_fixture(%{project_id: project.id})

      assert vocabulary(project.id, attr_id) == []

      {:ok, _} = Material.update_media_attribute_internal(media, attribute, ["AB-123-CD"])

      assert vocabulary(project.id, attr_id) == ["AB-123-CD"]
    end

    test "a value survives after the last incident using it drops it" do
      {project, attr_id} = project_with_open_attribute()
      attribute = Attribute.get_attribute(attr_id, project: project)
      media = media_fixture(%{project_id: project.id})

      {:ok, _} =
        Material.update_media_attribute_internal(media, attribute, ["KEEP-ME", "DROP-ME"])

      assert Enum.sort(vocabulary(project.id, attr_id)) == ["DROP-ME", "KEEP-ME"]

      # Remove it from the only incident that had it.
      {:ok, _} = Material.update_media_attribute_internal(media, attribute, ["KEEP-ME"])
      Material.invalidate_attribute_values_cache()

      # No longer in use...
      assert Material.get_values_of_attribute(attribute, projects: [project]) == ["KEEP-ME"]
      # ...but still in the vocabulary.
      assert Enum.sort(vocabulary(project.id, attr_id)) == ["DROP-ME", "KEEP-ME"]
    end

    test "the vocabulary only grows, and never duplicates" do
      {project, attr_id} = project_with_open_attribute(options: ["PREDEFINED"])
      attribute = Attribute.get_attribute(attr_id, project: project)

      for value <- [["PREDEFINED", "A"], ["A", "B"], ["B"]] do
        media = media_fixture(%{project_id: project.id})
        {:ok, _} = Material.update_media_attribute_internal(media, attribute, value)
      end

      vocab = vocabulary(project.id, attr_id)
      assert Enum.sort(vocab) == ["A", "B", "PREDEFINED"]
      assert Enum.uniq(vocab) == vocab
    end

    test "closed attributes never absorb anything" do
      project = project_fixture()

      {:ok, project} =
        Projects.update_project(project, %{
          "attributes" => %{
            "0" => %{
              "name" => "Impact",
              "type" => "multi_select",
              "options_json" => Jason.encode!(["Structure"])
            }
          }
        })

      attr = project.attributes |> Enum.find(&(&1.name == "Impact"))
      attribute = Attribute.get_attribute(attr.id, project: project)
      media = media_fixture(%{project_id: project.id})

      # `_internal` bypasses select validation, so this writes an off-list value.
      {:ok, _} = Material.update_media_attribute_internal(media, attribute, ["Not An Option"])

      assert vocabulary(project.id, attr.id) == ["Structure"]
    end

    test "a value too long to store is rejected instead of being silently dropped" do
      {project, attr_id} = project_with_open_attribute()
      attribute = Attribute.get_attribute(attr_id, project: project)
      media = media_fixture(%{project_id: project.id})

      long = String.duplicate("x", ProjectAttribute.max_option_length() + 1)

      {:error, changeset} =
        Material.update_media_attribute(media, attribute, %{
          "project_attributes" => %{"0" => %{"id" => attr_id, "value" => ["SHORT", long]}}
        })

      refute changeset.valid?

      assert changeset
             |> Ecto.Changeset.traverse_errors(fn {m, _} -> m end)
             |> Map.get(:project_attributes)
             |> Enum.any?(fn errs ->
               Enum.any?(Map.get(errs, :value, []), &String.contains?(&1, "too long"))
             end)

      # Nothing was written, so the incident and the vocabulary stay in step.
      assert vocabulary(project.id, attr_id) == []

      assert (Material.get_media!(media.id).project_attributes
              |> Enum.find(&(&1.id == attr_id))).value in [nil, []]
    end

    test "a full vocabulary refuses new values rather than diverging" do
      max = ProjectAttribute.max_options()
      full = Enum.map(1..max, &"PLATE-#{&1}")
      {project, attr_id} = project_with_open_attribute(options: full)
      attribute = Attribute.get_attribute(attr_id, project: project)
      media = media_fixture(%{project_id: project.id})

      # An existing value is still fine -- it needs no room.
      {:ok, _} =
        Material.update_media_attribute(media, attribute, %{
          "project_attributes" => %{"0" => %{"id" => attr_id, "value" => ["PLATE-1"]}}
        })

      # A brand-new one has nowhere to go, so it is refused.
      {:error, changeset} =
        Material.update_media_attribute(media, attribute, %{
          "project_attributes" => %{"0" => %{"id" => attr_id, "value" => ["PLATE-1", "OVERFLOW"]}}
        })

      refute changeset.valid?
    end

    test "every value in use is always a valid option (the invariant uncheck relies on)" do
      {project, attr_id} = project_with_open_attribute()
      attribute = Attribute.get_attribute(attr_id, project: project)

      for value <- [["A-1", "A-2"], ["A-2", "B-1"], ["C-1"]] do
        media = media_fixture(%{project_id: project.id})

        {:ok, _} =
          Material.update_media_attribute(media, attribute, %{
            "project_attributes" => %{"0" => %{"id" => attr_id, "value" => value}}
          })
      end

      Material.invalidate_attribute_values_cache()
      in_use = Material.get_values_of_attribute(attribute, projects: [project])
      stored = vocabulary(project.id, attr_id)

      assert Enum.sort(in_use -- stored) == [], "values in use that aren't stored options"
    end

    test "unchecking the flag leaves no stranded values" do
      {project, attr_id} = project_with_open_attribute()
      attribute = Attribute.get_attribute(attr_id, project: project)
      media = media_fixture(%{project_id: project.id})

      {:ok, _} = Material.update_media_attribute_internal(media, attribute, ["AB-123-CD"])

      # Close the attribute back up.
      project = Projects.get_project!(project.id)

      attrs =
        project.attributes
        |> Enum.map(
          &%{
            "id" => &1.id,
            "name" => &1.name,
            "type" => to_string(&1.type),
            "options_json" => Jason.encode!(&1.options),
            "allow_user_defined_options" =>
              if(&1.id == attr_id, do: "false", else: to_string(&1.allow_user_defined_options))
          }
        )
        |> Enum.with_index()
        |> Map.new(fn {a, i} -> {to_string(i), a} end)

      {:ok, closed_project} = Projects.update_project(project, %{"attributes" => attrs})
      closed = Attribute.get_attribute(attr_id, project: closed_project)

      refute closed.allow_user_defined_options
      # The value that was entered while open is now a legitimate option.
      assert "AB-123-CD" in Attribute.options(closed)

      # ...so re-saving the incident's existing value still validates.
      {:ok, _} =
        Material.update_media_attribute(media, closed, %{
          "project_attributes" => %{"0" => %{"id" => attr_id, "value" => ["AB-123-CD"]}}
        })
    end

    test "absorbs values arriving through a bulk import" do
      {project, attr_id} = project_with_open_attribute()

      cs =
        Material.bulk_import_change(
          %{
            "description" => "imported",
            "sensitive" => "Not Sensitive",
            "status" => "To Do",
            "license plates" => "BULK-1, BULK-2"
          },
          project
        )

      assert cs.valid?

      {:ok, _} =
        Material.bulk_import_create(
          %Platform.Material.Media{},
          %{
            "description" => "imported",
            "sensitive" => "Not Sensitive",
            "status" => "To Do",
            "license plates" => "BULK-1, BULK-2"
          },
          project
        )

      assert Enum.sort(vocabulary(project.id, attr_id)) == ["BULK-1", "BULK-2"]
    end
  end

  describe "get_attribute/2 option injection" do
    test "injects in-use values as options for user-defined-options project attributes" do
      {project, attr_id} = project_with_open_attribute(options: ["PREDEFINED"])
      attribute = Attribute.get_attribute(attr_id, project: project)

      media = media_fixture(%{project_id: project.id})

      {:ok, _} = Material.update_media_attribute_internal(media, attribute, ["IN-USE-PLATE"])

      Material.invalidate_attribute_values_cache()

      injected = Attribute.get_attribute(attr_id, project: project)
      options = Attribute.options(injected)

      assert "IN-USE-PLATE" in options
      # Injection must merge with, not replace, the predefined options.
      assert "PREDEFINED" in options
      assert Enum.uniq(options) == options
    end

    test "leaves closed project attributes' options untouched" do
      project = project_fixture()

      {:ok, project} =
        Projects.update_project(project, %{
          "attributes" => %{
            "0" => %{
              "name" => "Impact",
              "type" => "multi_select",
              "options_json" => Jason.encode!(["Structure"])
            }
          }
        })

      attr = project.attributes |> Enum.find(&(&1.name == "Impact"))

      assert Attribute.options(Attribute.get_attribute(attr.id, project: project)) == [
               "Structure"
             ]
    end
  end

  # Params for the project form as it'd be submitted from a page that loaded `project`.
  # `changes` are overrides by attribute name.
  defp form_params(project, changes \\ %{}) do
    attributes =
      project.attributes
      |> Enum.with_index()
      |> Map.new(fn {a, i} ->
        {to_string(i),
         Map.merge(
           %{
             "id" => a.id,
             "name" => a.name,
             "type" => to_string(a.type),
             "options_json" => Jason.encode!(a.options),
             "allow_user_defined_options" => to_string(a.allow_user_defined_options)
           },
           Map.get(changes, a.name, %{})
         )}
      end)

    %{"attributes" => attributes}
  end

  defp value_params(attr_id, value),
    do: %{"project_attributes" => %{"0" => %{"id" => attr_id, "value" => value}}}

  defp media_params(project, attr_id, value) do
    Map.merge(value_params(attr_id, value), %{
      "attr_description" => "some description",
      "attr_sensitive" => ["Not Sensitive"],
      "project_id" => project.id
    })
  end

  defp value_of(media, attr_id) do
    case Enum.find(Material.get_media!(media.id).project_attributes, &(&1.id == attr_id)) do
      nil -> nil
      %{value: value} -> value
    end
  end

  # Set a value and the options behind everyone's back.
  defp set_options(project, attr_id, options) do
    project = Projects.get_project!(project.id)

    project
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_embed(
      :attributes,
      Enum.map(project.attributes, fn a ->
        if a.id == attr_id, do: Ecto.Changeset.change(a, options: options), else: a
      end)
    )
    |> Repo.update!()
  end

  defp errors(changeset) do
    changeset |> errors_on() |> Map.get(:project_attributes) |> Enum.flat_map(&(&1[:value] || []))
  end

  describe "the limits only apply to new values of project attributes" do
    test "tags can be long, and there can be any number of them" do
      project = project_fixture()
      media = media_fixture(%{project_id: project.id})
      long = String.duplicate("x", 200)
      many = Enum.map(1..(@max + 1), &"tag-#{&1}")

      {:ok, media} =
        Material.update_media_attribute(
          media,
          Attribute.get_attribute(:tags, project: project),
          %{
            "attr_tags" => [long | many]
          }
        )

      assert media.attr_tags == [long | many]
      Material.invalidate_attribute_values_cache()

      # Now that the options include all of the above, both new and existing tags work
      other = media_fixture(%{project_id: project.id})
      tags = Attribute.get_attribute(:tags, project: project)
      assert length(Attribute.options(tags)) == @max + 2

      for value <- [["tag-1"], ["tag-1", "brand new"], [long, String.duplicate("y", 51)]] do
        assert {:ok, %{attr_tags: ^value}} =
                 Material.update_media_attribute(other, tags, %{"attr_tags" => value})
      end

      assert {:ok, %{attr_tags: ^many}} =
               Material.create_media(%{
                 "attr_description" => "some description",
                 "attr_sensitive" => ["Not Sensitive"],
                 "attr_tags" => many,
                 "project_id" => project.id
               })
    end

    test "existing options over the limits don't get in the way" do
      long = String.duplicate("x", 60)
      {project, attr_id} = project_with_open_attribute()
      options = [long | Enum.map(1..@max, &"PLATE-#{&1}")]
      project = set_options(project, attr_id, options)
      attribute = Attribute.get_attribute(attr_id, project: project)
      media = media_fixture(%{project_id: project.id})

      for value <- [["PLATE-1", "PLATE-#{@max}", long], ["PLATE-1"], []] do
        assert {:ok, _} =
                 Material.update_media_attribute(media, attribute, value_params(attr_id, value))

        assert value_of(media, attr_id) == value
      end

      assert {:error, _} =
               Material.update_media_attribute(media, attribute, value_params(attr_id, ["NEW"]))

      assert vocabulary(project.id, attr_id) == options
    end

    test "values that were removed from a full list don't block removing others" do
      {project, attr_id} = project_with_open_attribute(options: ["A", "B"])
      media = media_fixture(%{project_id: project.id})
      attribute = Attribute.get_attribute(attr_id, project: project)

      {:ok, _} =
        Material.update_media_attribute(media, attribute, value_params(attr_id, ["A", "B"]))

      project = set_options(project, attr_id, Enum.map(1..@max, &"PLATE-#{&1}"))
      # Without the values that are in use, so not via `get_attribute`
      attribute =
        Projects.get_project_attributes(project) |> Enum.find(&(&1.name == attr_id))

      assert {:ok, _} =
               Material.update_media_attribute(media, attribute, value_params(attr_id, ["A"]))

      assert value_of(media, attr_id) == ["A"]
    end

    test "making room by removing options that are still in use works" do
      full = Enum.map(1..@max, &"PLATE-#{&1}")
      {project, attr_id} = project_with_open_attribute(options: full)
      media = media_fixture(%{project_id: project.id})
      attribute = Attribute.get_attribute(attr_id, project: project)
      {:ok, _} = Material.update_media_attribute(media, attribute, value_params(attr_id, full))

      project = set_options(project, attr_id, Enum.take(full, @max - 12))
      Material.invalidate_attribute_values_cache()
      attribute = Attribute.get_attribute(attr_id, project: project)
      other = media_fixture(%{project_id: project.id})

      assert {:ok, _} =
               Material.update_media_attribute(other, attribute, value_params(attr_id, ["NEW"]))

      assert "NEW" in vocabulary(project.id, attr_id)
    end

    test "whitespace doesn't create blank or near-duplicate options" do
      {project, attr_id} = project_with_open_attribute(options: ["AB 1", " KEPT "])
      attribute = Attribute.get_attribute(attr_id, project: project)
      media = media_fixture(%{project_id: project.id})

      for {value, expected} <- [
            {[" AB 1 ", "AB 1", "", "  ", "\tNEW\n"], ["AB 1", "NEW"]},
            # An option that the owner has defined like this is still usable
            {[" KEPT "], [" KEPT "]},
            {["", " "], []}
          ] do
        assert {:ok, media} =
                 Material.update_media_attribute(media, attribute, value_params(attr_id, value))

        assert value_of(media, attr_id) == expected
      end

      assert vocabulary(project.id, attr_id) == ["AB 1", " KEPT ", "NEW"]
    end

    test "malformed values are refused instead of raising" do
      {project, attr_id} = project_with_open_attribute()
      attribute = Attribute.get_attribute(attr_id, project: project)
      media = media_fixture(%{project_id: project.id})

      for value <- ["scalar", [1], [nil], [%{"a" => "b"}]] do
        assert {:error, changeset} =
                 Material.update_media_attribute(media, attribute, value_params(attr_id, value))

        assert errors(changeset) == ["Must be a list of text values."]
      end
    end
  end

  describe "every way of writing a value stores it as an option" do
    test "creating an incident" do
      {project, attr_id} = project_with_open_attribute()

      {:ok, media} = Material.create_media(media_params(project, attr_id, ["A"]))
      assert value_of(media, attr_id) == ["A"]
      assert vocabulary(project.id, attr_id) == ["A"]

      {:ok, media} =
        Material.create_media_audited(
          Platform.Accounts.get_auto_account(),
          media_params(project, attr_id, ["A", "B"])
        )

      assert value_of(media, attr_id) == ["A", "B"]
      assert vocabulary(project.id, attr_id) == ["A", "B"]
    end

    test "creating and updating an incident through the API" do
      {project, attr_id} = project_with_open_attribute()

      token =
        Platform.APIFixtures.api_token_fixture(%{
          project_id: project.id,
          permissions: [:read, :edit]
        })

      post = fn path, params ->
        Phoenix.ConnTest.build_conn()
        |> Plug.Conn.put_req_header("authorization", "Bearer #{token.value}")
        |> Phoenix.ConnTest.dispatch(PlatformWeb.Endpoint, :post, path, params)
        |> Phoenix.ConnTest.json_response(200)
      end

      %{"result" => %{"slug" => slug}} =
        post.("/api/v2/incidents/new", %{
          "description" => "some description",
          "sensitive" => ["Not Sensitive"],
          attr_id => ["A"]
        })

      assert vocabulary(project.id, attr_id) == ["A"]

      post.("/api/v2/update/#{slug}/#{attr_id}", %{"value" => ["A", "B"]})
      assert vocabulary(project.id, attr_id) == ["A", "B"]
    end

    test "copying an incident to another project uses that project's attribute" do
      {source_project, source_id} = project_with_open_attribute()
      {destination, destination_id} = project_with_open_attribute(options: ["OTHER"])
      user = Platform.Accounts.get_auto_account()

      {:ok, media} = Material.create_media(media_params(source_project, source_id, ["A"]))

      {:ok, copy} =
        Material.copy_media_to_project_audited(
          Material.get_media!(media.id),
          Projects.get_project!(destination.id),
          user
        )

      assert value_of(copy, destination_id) == ["A"]
      assert vocabulary(destination.id, destination_id) == ["OTHER", "A"]
      assert vocabulary(source_project.id, source_id) == ["A"]

      # When it doesn't fit, the attribute is skipped, but the incident is still copied --
      # including when the project we were given is out of date.
      set_options(destination, destination_id, Enum.map(1..@max, &"PLATE-#{&1}"))

      {:ok, copy} =
        Material.copy_media_to_project_audited(Material.get_media!(media.id), destination, user)

      assert value_of(copy, destination_id) == nil
      assert length(vocabulary(destination.id, destination_id)) == @max
    end

    test "moving an incident back to a project" do
      {project, attr_id} = project_with_open_attribute()
      other = project_fixture()

      for move <- [&Material.update_media/2, &Material.update_media_project/2] do
        set_options(project, attr_id, [])
        {:ok, media} = Material.create_media(media_params(project, attr_id, ["A"]))
        {:ok, _} = move.(Material.get_media!(media.id), %{"project_id" => other.id})

        # No longer in use, so the owner cleans it up
        project = set_options(project, attr_id, [])

        {:ok, _} = move.(Material.get_media!(media.id), %{"project_id" => project.id})
        assert vocabulary(project.id, attr_id) == ["A"]

        # ...or there's no room for it anymore
        {:ok, _} = move.(Material.get_media!(media.id), %{"project_id" => other.id})
        set_options(project, attr_id, Enum.map(1..@max, &"PLATE-#{&1}"))

        assert {:error, %{valid?: false}} =
                 move.(Material.get_media!(media.id), %{"project_id" => project.id})

        assert Material.get_media!(media.id).project_id == other.id

        # Moving it out of any project has nowhere to store the values, and is fine
        if move == (&Material.update_media_project/2),
          do: assert({:ok, _} = move.(Material.get_media!(media.id), %{"project_id" => nil}))
      end
    end

    test "previewing an import catches values that only overflow together" do
      {project, _} = project_with_open_attribute(options: Enum.map(1..(@max - 2), &"PLATE-#{&1}"))

      items =
        for plates <- ["A", "A, B", "C", "B, PLATE-1"] do
          %{
            "description" => "imported",
            "sensitive" => "Not Sensitive",
            "status" => "To Do",
            "license plates" => plates
          }
        end

      assert Material.bulk_import_changes(items, project) |> Enum.map(& &1.valid?) ==
               [true, true, false, true]

      # If it's imported regardless, that incident is refused
      results = Enum.map(items, &Material.bulk_import_create(&1, project))
      assert [{:ok, _}, {:ok, _}, {:error, %Ecto.Changeset{}}, {:ok, _}] = results
    end
  end

  describe "a value and its option are written together" do
    test "a value that no longer fits is refused, even if it did when it was validated" do
      {project, attr_id} = project_with_open_attribute()
      user = Platform.Accounts.get_auto_account()
      media = media_fixture(%{project_id: project.id})
      # We hold on to an attribute from before the options filled up
      attribute = Attribute.get_attribute(attr_id, project: project)
      _ = Projects.get_project(project.id)
      set_options(project, attr_id, Enum.map(1..@max, &"PLATE-#{&1}"))
      params = value_params(attr_id, ["NEW"])

      assert {:error, cs} = Material.update_media_attribute(media, attribute, params)
      assert [message] = errors(cs)
      assert message =~ "maximum of #{@max}"
      assert {:error, _} = Material.update_media_attributes(media, [attribute], params)
      updates = Material.get_media!(media.id).updates

      assert {:error, _} =
               Material.update_media_attribute_audited(media, attribute, user, params)

      assert Material.get_media!(media.id).updates == updates
      assert value_of(media, attr_id) == nil

      count = Repo.aggregate(Material.Media, :count)
      params = media_params(project, attr_id, ["NEW"])
      assert {:error, %Ecto.Changeset{}} = Material.create_media(params)
      assert {:error, %Ecto.Changeset{}} = Material.create_media_audited(user, params)
      assert Repo.aggregate(Material.Media, :count) == count
      refute "NEW" in vocabulary(project.id, attr_id)
    end

    test "a new value is refused if the attribute was closed in the meantime" do
      {project, attr_id} = project_with_open_attribute(options: ["A"])
      media = media_fixture(%{project_id: project.id})
      attribute = Attribute.get_attribute(attr_id, project: project)

      {:ok, _} =
        Projects.update_project(
          project,
          form_params(project, %{
            "License Plates" => %{"allow_user_defined_options" => "false"}
          })
        )

      assert {:error, changeset} =
               Material.update_media_attribute(media, attribute, value_params(attr_id, ["B"]))

      assert [message] = errors(changeset)
      assert message =~ "no longer allows new values"

      assert {:ok, _} =
               Material.update_media_attribute(media, attribute, value_params(attr_id, ["A"]))
    end

    test "does not write to or lock the project if there's nothing new" do
      {project, attr_id} = project_with_open_attribute(options: ["A"])
      attribute = Attribute.get_attribute(attr_id, project: project)
      media = media_fixture(%{project_id: project.id})
      test = self()

      :telemetry.attach(
        "#{inspect(test)}",
        [:platform, :repo, :query],
        fn _, _, %{query: query}, _ -> if self() == test, do: send(test, {:query, query}) end,
        nil
      )

      {:ok, _} = Material.update_media_attribute(media, attribute, value_params(attr_id, ["A"]))
      :telemetry.detach("#{inspect(test)}")

      {:messages, messages} = Process.info(self(), :messages)
      queries = for {:query, query} <- messages, do: query
      assert Enum.any?(queries, &(&1 =~ ~s(UPDATE "media")))
      refute Enum.any?(queries, &(&1 =~ ~s(UPDATE "projects") or &1 =~ "FOR NO KEY UPDATE"))
    end
  end

  describe "saving project settings from an out-of-date page" do
    setup do
      {project, attr_id} = project_with_open_attribute(options: ["A", "B"])

      # The owner has loaded `project`; meanwhile, someone uses a new value.
      {:ok, _} = Material.create_media(media_params(project, attr_id, ["NEW"]))
      assert vocabulary(project.id, attr_id) == ["A", "B", "NEW"]

      %{project: project, attr_id: attr_id}
    end

    test "keeps new values, and applies the owner's own changes", %{project: project, attr_id: id} do
      for {options, expected} <- [
            # Nothing changed
            {["A", "B"], ["A", "B", "NEW"]},
            # Removed, added, and both
            {["B"], ["B", "NEW"]}
          ] do
        {:ok, updated} =
          Projects.update_project(
            project,
            form_params(project, %{
              "License Plates" => %{"options_json" => Jason.encode!(options), "name" => "Plates"}
            })
          )

        assert vocabulary(project.id, id) == expected
        assert Enum.find(updated.attributes, &(&1.id == id)).options == expected
      end

      {:ok, _} =
        Projects.update_project(
          project,
          form_params(project, %{"License Plates" => %{"options_json" => ~s(["C", "B"])}})
        )

      assert vocabulary(project.id, id) == ["C", "B", "NEW"]
    end

    test "the owner can remove a value that's in use once they've seen it", %{
      project: project,
      attr_id: id
    } do
      project = Projects.get_project!(project.id)

      {:ok, _} =
        Projects.update_project(
          project,
          form_params(project, %{"License Plates" => %{"options_json" => ~s(["A"])}})
        )

      assert vocabulary(project.id, id) == ["A"]
    end

    test "keeps new values when that save turns the setting off", %{project: project, attr_id: id} do
      {:ok, updated} =
        Projects.update_project(
          project,
          form_params(project, %{"License Plates" => %{"allow_user_defined_options" => "false"}})
        )

      attribute = Enum.find(updated.attributes, &(&1.id == id))
      refute attribute.allow_user_defined_options
      assert attribute.options == ["A", "B", "NEW"]
    end

    test "keeps new values when adding, deleting, or reordering attributes and groups", %{
      project: project,
      attr_id: id
    } do
      with_other =
        form_params(project)
        |> put_in(["attributes", "99"], %{"name" => "Notes", "type" => "text"})

      {:ok, updated} = Projects.update_project(project, with_other)
      assert vocabulary(project.id, id) == ["A", "B", "NEW"]
      notes = Enum.find(updated.attributes, &(&1.name == "Notes"))

      stale = %{updated | attributes: project.attributes ++ [notes]}

      {:ok, _} =
        Projects.update_project(stale, %{
          attributes: Enum.map(stale.attributes, &Map.from_struct(%{&1 | ordering: 3})),
          attribute_groups: [%{name: "Group", member_ids: [id]}]
        })

      assert vocabulary(project.id, id) == ["A", "B", "NEW"]

      {:ok, _} = Projects.delete_project_attribute(stale, notes.id)
      assert vocabulary(project.id, id) == ["A", "B", "NEW"]
      refute Enum.any?(Projects.get_project!(project.id).attributes, &(&1.id == notes.id))

      {:ok, _} = Projects.update_project(project, %{"name" => "Renamed"})
      {:ok, _} = Projects.update_project_active(project, false)
      assert vocabulary(project.id, id) == ["A", "B", "NEW"]
    end

    test "keeps attributes that were created in the meantime", %{project: project, attr_id: id} do
      {:ok, updated} =
        Projects.update_project(
          Projects.get_project!(project.id),
          form_params(Projects.get_project!(project.id))
          |> put_in(["attributes", "99"], %{
            "name" => "Callsigns",
            "type" => "multi_select",
            "allow_user_defined_options" => "true"
          })
        )

      callsigns = Enum.find(updated.attributes, &(&1.name == "Callsigns")).id
      media = media_fixture(%{project_id: project.id})
      attribute = Attribute.get_attribute(callsigns, project: updated)
      params = value_params(callsigns, ["C-1"])
      {:ok, _} = Material.update_media_attribute(media, attribute, params)

      {:ok, _} =
        Projects.update_project(
          project,
          form_params(project, %{"License Plates" => %{"options_json" => ~s(["A"])}})
        )

      assert vocabulary(project.id, id) == ["A", "NEW"]
      assert vocabulary(project.id, callsigns) == ["C-1"]
    end

    test "fails if the owner's additions no longer fit", %{project: project, attr_id: id} do
      submit = fn options ->
        Projects.update_project(
          project,
          form_params(project, %{
            "License Plates" => %{"options_json" => Jason.encode!(options)}
          })
        )
      end

      full = ["A", "B"] ++ Enum.map(1..(@max - 2), &"PLATE-#{&1}")
      assert {:error, changeset} = submit.(full)

      assert Enum.any?(errors_on(changeset).attributes, fn errors ->
               Enum.any?(errors[:options] || [], &(&1 =~ "there would be #{@max + 1}"))
             end)

      assert vocabulary(project.id, id) == ["A", "B", "NEW"]

      # Removing one makes it fit
      assert {:ok, _} = submit.(tl(full))
      assert length(vocabulary(project.id, id)) == @max
      assert "NEW" in vocabulary(project.id, id)
    end
  end
end
