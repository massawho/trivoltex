defmodule Trivoltex.Energy.ReadingTest do
  use Trivoltex.DataCase, async: true

  alias Trivoltex.Energy.Reading

  describe "changeset/2" do
    test "requires device_id to be set on the struct" do
      changeset = Reading.changeset(%Reading{}, %{pa: 100.5})

      refute changeset.valid?
      assert %{device_id: ["can't be blank"]} = errors_on(changeset)
    end

    test "does not cast device_id or id from attrs" do
      changeset =
        Reading.changeset(%Reading{}, %{
          id: Uniq.UUID.uuid7(),
          device_id: Uniq.UUID.uuid7(),
          pa: 100.5
        })

      refute changeset.valid?
      assert is_nil(Ecto.Changeset.get_change(changeset, :id))
      assert is_nil(Ecto.Changeset.get_change(changeset, :device_id))
      assert %{device_id: ["can't be blank"]} = errors_on(changeset)
    end

    test "is valid when device_id is present on struct even with no metric attrs" do
      changeset = Reading.changeset(%Reading{device_id: Uniq.UUID.uuid7()}, %{})

      assert changeset.valid?
    end

    test "casts integer and numeric string metrics to floats" do
      changeset =
        Reading.changeset(%Reading{device_id: Uniq.UUID.uuid7()}, %{
          "pa" => 100,
          "freq" => "60.0",
          "ept_g" => 42.5
        })

      assert changeset.valid?
      assert Ecto.Changeset.get_change(changeset, :pa) == 100.0
      assert Ecto.Changeset.get_change(changeset, :freq) == 60.0
      assert Ecto.Changeset.get_change(changeset, :ept_g) == 42.5
    end

    test "rejects non-numeric metric values" do
      changeset =
        Reading.changeset(%Reading{device_id: Uniq.UUID.uuid7()}, %{
          pa: "invalid",
          uarms: %{nested: 1}
        })

      refute changeset.valid?
      assert %{pa: ["is invalid"], uarms: ["is invalid"]} = errors_on(changeset)
    end
  end
end
