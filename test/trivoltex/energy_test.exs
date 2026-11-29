defmodule Trivoltex.EnergyTest do
  use Trivoltex.DataCase, async: true

  alias Trivoltex.Energy

  describe "devices" do
    alias Trivoltex.Energy.Device

    import Trivoltex.EnergyFixtures

    @invalid_attrs %{ref: nil, name: nil}

    test "list_devices/0 returns an empty list when no devices exist" do
      assert Energy.list_devices() == []
    end

    test "list_devices/0 returns all devices" do
      device_1 = device_fixture()
      device_2 = device_fixture()
      devices = Energy.list_devices()

      assert length(devices) == 2
      assert device_1 in devices
      assert device_2 in devices
    end

    test "get_device!/1 returns the device with given id" do
      device = device_fixture()
      assert Energy.get_device!(device.id) == device
    end

    test "get_device!/1 raises when device does not exist" do
      assert_raise Ecto.NoResultsError, fn ->
        Energy.get_device!(Uniq.UUID.uuid7())
      end
    end

    test "create_device/1 with valid data creates a device with UUIDv7 id" do
      valid_attrs = %{
        ref: "some ref",
        name: "some name",
        description: "some description"
      }

      assert {:ok, %Device{} = device} = Energy.create_device(valid_attrs)
      assert {:ok, %Uniq.UUID{version: 7}} = Uniq.UUID.info(device.id)
      assert device.ref == "some ref"
      assert device.name == "some name"
      assert device.description == "some description"
    end

    test "create_device/1 allows omitting optional description" do
      assert {:ok, %Device{} = device} =
               Energy.create_device(%{ref: "meter-only-ref", name: "Meter"})

      assert device.ref == "meter-only-ref"
      assert device.name == "Meter"
      assert is_nil(device.description)
    end

    test "create_device/1 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{} = changeset} = Energy.create_device(@invalid_attrs)
      assert %{ref: ["can't be blank"], name: ["can't be blank"]} = errors_on(changeset)
    end

    test "create_device/1 with duplicate ref returns error changeset" do
      device = device_fixture(%{ref: "dup-meter-01"})

      assert {:error, %Ecto.Changeset{} = changeset} =
               Energy.create_device(%{ref: device.ref, name: "Another meter"})

      assert %{ref: ["has already been taken"]} = errors_on(changeset)
    end

    test "update_device/2 with valid data updates the device" do
      device = device_fixture()

      update_attrs = %{
        ref: "some updated ref",
        name: "some updated name",
        description: "some updated description"
      }

      assert {:ok, %Device{} = device} = Energy.update_device(device, update_attrs)
      assert device.ref == "some updated ref"
      assert device.name == "some updated name"
      assert device.description == "some updated description"
    end

    test "update_device/2 with invalid data returns error changeset" do
      device = device_fixture()
      assert {:error, %Ecto.Changeset{}} = Energy.update_device(device, @invalid_attrs)
      assert device == Energy.get_device!(device.id)
    end

    test "update_device/2 with duplicate ref returns error changeset" do
      existing = device_fixture(%{ref: "taken-ref"})
      device = device_fixture(%{ref: "other-ref"})

      assert {:error, %Ecto.Changeset{} = changeset} =
               Energy.update_device(device, %{ref: existing.ref})

      assert %{ref: ["has already been taken"]} = errors_on(changeset)
    end

    test "delete_device/1 deletes the device" do
      device = device_fixture()
      assert {:ok, %Device{}} = Energy.delete_device(device)
      assert_raise Ecto.NoResultsError, fn -> Energy.get_device!(device.id) end
    end

    test "change_device/1 returns a device changeset" do
      device = device_fixture()
      assert %Ecto.Changeset{} = Energy.change_device(device)
    end

    test "change_device/2 applies attribute changes to changeset" do
      device = device_fixture()
      changeset = Energy.change_device(device, %{description: "Panel A"})

      assert %Ecto.Changeset{valid?: true} = changeset
      assert Ecto.Changeset.get_change(changeset, :description) == "Panel A"
    end
  end
end
