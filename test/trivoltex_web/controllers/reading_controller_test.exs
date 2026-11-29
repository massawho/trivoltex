defmodule TrivoltexWeb.ReadingControllerTest do
  use TrivoltexWeb.ConnCase, async: true

  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy

  describe "POST /api/v1/readings" do
    test "creates a reading for a matching string device_ref", %{conn: conn} do
      device = device_fixture(%{ref: "meter-abc"})

      payload = %{
        "id" => device.ref,
        "pa" => 123.4,
        "pb" => 56.7,
        "pc" => 89.0,
        "pt" => 269.1,
        "uarms" => 220.5,
        "freq" => 60.0,
        "ept_g" => 15.2,
        "ept_c" => 42.8
      }

      conn = post(conn, ~p"/api/v1/readings", payload)

      assert text_response(conn, 201) == "OK"

      assert [reading] = Energy.list_readings()
      assert reading.device_id == device.id
      assert reading.id != device.ref
      assert reading.pa == 123.4
      assert reading.pb == 56.7
      assert reading.pc == 89.0
      assert reading.pt == 269.1
      assert reading.uarms == 220.5
      assert reading.freq == 60.0
      assert reading.ept_g == 15.2
      assert reading.ept_c == 42.8
      assert is_nil(reading.tpsd)
    end

    test "creates a reading when device_ref id is sent as an integer", %{conn: conn} do
      device = device_fixture(%{ref: "10042"})

      conn =
        post(conn, ~p"/api/v1/readings", %{
          "id" => 10_042,
          "pa" => 50.0,
          "sa" => 55.5,
          "tpsd" => 36.2
        })

      assert text_response(conn, 201) == "OK"

      assert [reading] = Energy.list_readings()
      assert reading.device_id == device.id
      assert reading.pa == 50.0
      assert reading.sa == 55.5
      assert reading.tpsd == 36.2
      assert is_nil(reading.ept_g)
    end

    test "returns 422 when id is missing", %{conn: conn} do
      conn = post(conn, ~p"/api/v1/readings", %{"pa" => 10.0})

      assert text_response(conn, 422) == "invalid_device_id"
      assert Energy.list_readings() == []
    end

    test "returns 422 when id is blank or has invalid type", %{conn: conn} do
      for invalid_id <- ["", "   ", ["123"], %{"ref" => "123"}] do
        conn = post(conn, ~p"/api/v1/readings", %{"id" => invalid_id, "pa" => 10.0})

        assert text_response(conn, 422) == "invalid_device_id"
      end

      assert Energy.list_readings() == []
    end

    test "returns 422 when device is not found", %{conn: conn} do
      conn = post(conn, ~p"/api/v1/readings", %{"id" => "unknown-meter", "pa" => 10.0})

      assert text_response(conn, 422) == "device_not_found"
      assert Energy.list_readings() == []
    end

    test "returns 422 when metric values are invalid", %{conn: conn} do
      device = device_fixture()

      conn =
        post(conn, ~p"/api/v1/readings", %{
          "id" => device.ref,
          "pa" => "not_a_float"
        })

      assert text_response(conn, 422) == "invalid_reading"
      assert Energy.list_readings() == []
    end
  end
end
