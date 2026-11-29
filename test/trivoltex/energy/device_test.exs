defmodule Trivoltex.Energy.DeviceTest do
  use Trivoltex.DataCase, async: true

  alias Trivoltex.Energy.Device

  describe "changeset/2" do
    test "valid with required ref, name, and optional description" do
      changeset =
        Device.changeset(%Device{}, %{
          ref: "meter-01",
          name: "Main meter",
          description: "Main panel"
        })

      assert changeset.valid?
      assert Ecto.Changeset.get_change(changeset, :ref) == "meter-01"
      assert Ecto.Changeset.get_change(changeset, :name) == "Main meter"
      assert Ecto.Changeset.get_change(changeset, :description) == "Main panel"
    end

    test "valid with only required ref and name" do
      changeset = Device.changeset(%Device{}, %{ref: "meter-01", name: "Main meter"})

      assert changeset.valid?
    end

    test "invalid when ref is missing or blank" do
      for attrs <- [
            %{name: "Main meter"},
            %{ref: nil, name: "Main meter"},
            %{ref: "", name: "Main meter"}
          ] do
        changeset = Device.changeset(%Device{}, attrs)
        refute changeset.valid?
        assert %{ref: ["can't be blank"]} = errors_on(changeset)
      end
    end

    test "invalid when name is missing or blank" do
      for attrs <- [
            %{ref: "meter-01"},
            %{ref: "meter-01", name: nil},
            %{ref: "meter-01", name: ""}
          ] do
        changeset = Device.changeset(%Device{}, attrs)
        refute changeset.valid?
        assert %{name: ["can't be blank"]} = errors_on(changeset)
      end
    end

    test "ignores unpermitted fields such as id" do
      custom_id = Uniq.UUID.uuid7()

      changeset =
        Device.changeset(%Device{}, %{id: custom_id, ref: "meter-01", name: "Main meter"})

      assert changeset.valid?
      assert is_nil(Ecto.Changeset.get_change(changeset, :id))
    end
  end
end
