defmodule Trivoltex.Energy.DeviceTest do
  use Trivoltex.DataCase, async: true

  alias Trivoltex.Energy
  alias Trivoltex.Energy.Device

  describe "role and include_in_overview" do
    test "defaults to role :auto and include_in_overview true" do
      {:ok, device} = Energy.create_device(%{ref: "DEV-DEF-1", name: "Default Meter"})
      assert device.role == :auto
      assert device.include_in_overview == true
    end

    test "accepts valid role enum values and rejects unknown roles" do
      for role <- [:auto, :bidirectional, :generation, :consumption] do
        changeset = Device.changeset(%Device{}, %{ref: "R-#{role}", name: "M", role: role})
        assert changeset.valid?
      end

      bad = Device.changeset(%Device{}, %{ref: "R-BAD", name: "M", role: :unknown_mode})
      refute bad.valid?
      assert %{role: [_]} = errors_on(bad)
    end

    test "resolve_role/2 honors explicit role and falls back to capabilities for :auto" do
      assert Device.resolve_role(:generation, %{has_ept_g?: false, has_ept_c?: false}) ==
               :generation

      assert Device.resolve_role(:consumption, %{has_ept_g?: true, has_ept_c?: true}) ==
               :consumption

      assert Device.resolve_role(:auto, %{has_ept_g?: true, has_ept_c?: false}) == :bidirectional
      assert Device.resolve_role(:auto, %{has_ept_g?: false, has_ept_c?: false}) == :consumption
    end
  end
end
