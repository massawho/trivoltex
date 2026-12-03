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

    test "parent_device_id links submeters, rejects self/cycles, and nilifies on parent delete" do
      main = device_fixture(%{name: "SW Bidirec. Lite", ref: "main-bidir", role: :bidirectional})
      sub = device_fixture(%{name: "SM-31W", ref: "sub-load", role: :consumption})

      assert {:ok, updated_sub} = Energy.update_device(sub, %{parent_device_id: main.id})
      assert updated_sub.parent_device_id == main.id

      # Self-parenting rejected
      assert {:error, self_cs} = Energy.update_device(main, %{parent_device_id: main.id})
      assert %{parent_device_id: ["cannot be the device itself"]} = errors_on(self_cs)

      # Circular hierarchy (main -> sub -> main) rejected
      assert {:error, cycle_cs} = Energy.update_device(main, %{parent_device_id: sub.id})

      assert %{parent_device_id: ["cannot create a circular submeter hierarchy"]} =
               errors_on(cycle_cs)

      # Parent candidates for main exclude main itself and its descendant sub
      candidate_ids = Energy.list_parent_candidates(main.id) |> Enum.map(& &1.id)
      refute main.id in candidate_ids
      refute sub.id in candidate_ids

      # Deleting parent nilifies child's parent_device_id
      assert {:ok, _} = Energy.delete_device(main)
      assert Energy.get_device!(sub.id).parent_device_id == nil
    end
  end

  describe "readings" do
    alias Trivoltex.Energy.Reading

    import Trivoltex.EnergyFixtures

    @invalid_metric_attrs %{
      pa: "not_a_float",
      freq: "invalid"
    }

    test "list_readings/0 returns an empty list when no readings exist" do
      assert Energy.list_readings() == []
    end

    test "list_readings/0 returns all readings" do
      reading_1 = reading_fixture()
      reading_2 = reading_fixture()
      readings = Energy.list_readings()

      assert length(readings) == 2
      assert reading_1 in readings
      assert reading_2 in readings
    end

    test "get_reading!/1 returns the reading with given id" do
      reading = reading_fixture()
      assert Energy.get_reading!(reading.id) == reading
    end

    test "get_reading!/1 raises when reading does not exist" do
      assert_raise Ecto.NoResultsError, fn ->
        Energy.get_reading!(Uniq.UUID.uuid7())
      end
    end

    test "create_reading/2 with valid data creates a reading" do
      device = device_fixture()

      valid_attrs = %{
        ubrms: 120.5,
        pga: 120.5,
        tpsd: 120.5,
        eqb: 120.5,
        ept_g: 120.5,
        qc: 120.5,
        ucrms: 120.5,
        pgb: 120.5,
        sb: 120.5,
        yubuc: 120.5,
        ept_c: 120.5,
        freq: 120.5,
        st: 120.5,
        pfc: 120.5,
        pa: 120.5,
        sa: 120.5,
        uarms: 120.5,
        yuauc: 120.5,
        pft: 120.5,
        pgc: 120.5,
        pb: 120.5,
        ibrms: 120.5,
        pfb: 120.5,
        qt: 120.5,
        eqt: 120.5,
        pt: 120.5,
        epc: 120.5,
        eqa: 120.5,
        eqc: 120.5,
        epa: 120.5,
        qb: 120.5,
        pc: 120.5,
        yuaub: 120.5,
        ept: 120.5,
        epb: 120.5,
        icrms: 120.5,
        iarms: 120.5,
        pfa: 120.5,
        qa: 120.5,
        itrms: 120.5,
        sc: 120.5
      }

      assert {:ok, %Reading{} = reading} = Energy.create_reading(device.ref, valid_attrs)
      assert {:ok, %Uniq.UUID{version: 7}} = Uniq.UUID.info(reading.id)
      assert reading.device_id == device.id
      assert reading.inserted_at != nil
      assert reading.ubrms == 120.5
      assert reading.pga == 120.5
      assert reading.tpsd == 120.5
      assert reading.eqb == 120.5
      assert reading.ept_g == 120.5
      assert reading.qc == 120.5
      assert reading.ucrms == 120.5
      assert reading.pgb == 120.5
      assert reading.sb == 120.5
      assert reading.yubuc == 120.5
      assert reading.ept_c == 120.5
      assert reading.freq == 120.5
      assert reading.st == 120.5
      assert reading.pfc == 120.5
      assert reading.pa == 120.5
      assert reading.sa == 120.5
      assert reading.uarms == 120.5
      assert reading.yuauc == 120.5
      assert reading.pft == 120.5
      assert reading.pgc == 120.5
      assert reading.pb == 120.5
      assert reading.ibrms == 120.5
      assert reading.pfb == 120.5
      assert reading.qt == 120.5
      assert reading.eqt == 120.5
      assert reading.pt == 120.5
      assert reading.epc == 120.5
      assert reading.eqa == 120.5
      assert reading.eqc == 120.5
      assert reading.epa == 120.5
      assert reading.qb == 120.5
      assert reading.pc == 120.5
      assert reading.yuaub == 120.5
      assert reading.ept == 120.5
      assert reading.epb == 120.5
      assert reading.icrms == 120.5
      assert reading.iarms == 120.5
      assert reading.pfa == 120.5
      assert reading.qa == 120.5
      assert reading.itrms == 120.5
      assert reading.sc == 120.5
    end

    test "create_reading/2 accepts an integer device_ref matching a device" do
      device = device_fixture(%{ref: "42001"})

      assert {:ok, %Reading{} = reading} =
               Energy.create_reading(42_001, %{pa: 250.25, freq: 60.0})

      assert reading.device_id == device.id
      assert reading.pa == 250.25
      assert reading.freq == 60.0
    end

    test "create_reading/2 supports partial SM-3W Lite Bidirecional payloads with string keys" do
      device = device_fixture()

      attrs = %{
        "pa" => 110.5,
        "pt" => 330.0,
        "uarms" => 220.1,
        "freq" => 60.0,
        "ept_g" => 12.4,
        "ept_c" => 85.6
      }

      assert {:ok, %Reading{} = reading} = Energy.create_reading(device.ref, attrs)
      assert reading.device_id == device.id
      assert reading.pa == 110.5
      assert reading.pt == 330.0
      assert reading.uarms == 220.1
      assert reading.freq == 60.0
      assert reading.ept_g == 12.4
      assert reading.ept_c == 85.6
      assert is_nil(reading.sa)
      assert is_nil(reading.tpsd)
    end

    test "create_reading/2 ignores unknown attributes and device_id overrides" do
      device = device_fixture()
      other_device = device_fixture()

      attrs = %{
        "pa" => 10.0,
        "device_id" => other_device.id,
        "unknown_field" => 999.0
      }

      assert {:ok, %Reading{} = reading} = Energy.create_reading(device.ref, attrs)
      assert reading.device_id == device.id
      assert reading.pa == 10.0
    end

    test "create_reading/2 with invalid metric data returns error changeset" do
      device = device_fixture()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Energy.create_reading(device.ref, @invalid_metric_attrs)

      assert %{pa: ["is invalid"], freq: ["is invalid"]} = errors_on(changeset)
    end

    test "create_reading/2 with unknown device_ref returns device_not_found" do
      assert {:error, :device_not_found} =
               Energy.create_reading("nonexistent-device", %{pa: 10.0})

      assert {:error, :device_not_found} = Energy.create_reading(999_999, %{pa: 10.0})
    end

    test "create_reading/2 with invalid device_ref returns invalid_device_id" do
      for invalid_ref <- [nil, "", "   ", 12.34, :atom, %{}, []] do
        assert {:error, :invalid_device_id} = Energy.create_reading(invalid_ref, %{pa: 10.0})
      end
    end

    test "change_reading/1 returns a reading changeset" do
      reading = reading_fixture()
      assert %Ecto.Changeset{valid?: true} = Energy.change_reading(reading)
    end

    test "change_reading/2 applies metric changes and validates types" do
      reading = reading_fixture()
      changeset = Energy.change_reading(reading, %{freq: 59.9})

      assert %Ecto.Changeset{valid?: true} = changeset
      assert Ecto.Changeset.get_change(changeset, :freq) == 59.9

      invalid_changeset = Energy.change_reading(reading, %{freq: "bad"})
      refute invalid_changeset.valid?
      assert %{freq: ["is invalid"]} = errors_on(invalid_changeset)
    end
  end
end
