defmodule TrivoltexWeb.DeviceLiveTest do
  use TrivoltexWeb.ConnCase

  import Phoenix.LiveViewTest
  import Trivoltex.EnergyFixtures

  @create_attrs %{name: "some name", description: "some description", ref: 42}
  @update_attrs %{name: "some updated name", description: "some updated description", ref: 43}
  @invalid_attrs %{name: nil, description: nil, ref: nil}
  defp create_device(_) do
    device = device_fixture()

    %{device: device}
  end

  describe "Index" do
    setup [:create_device]

    test "lists all devices", %{conn: conn, device: device} do
      {:ok, _index_live, html} = live(conn, ~p"/devices")

      assert html =~ "Lista de Dispositivos"
      assert html =~ device.name
    end

    test "saves new device", %{conn: conn} do
      {:ok, index_live, _html} = live(conn, ~p"/devices")

      assert {:ok, form_live, _} =
               index_live
               |> element("a", "Novo Dispositivo")
               |> render_click()
               |> follow_redirect(conn, ~p"/devices/new")

      assert render(form_live) =~ "Novo Dispositivo"

      assert form_live
             |> form("#device-form", device: @invalid_attrs)
             |> render_change() =~ "não pode ficar em branco"

      assert {:ok, index_live, _html} =
               form_live
               |> form("#device-form", device: @create_attrs)
               |> render_submit()
               |> follow_redirect(conn, ~p"/devices")

      html = render(index_live)
      assert html =~ "Dispositivo cadastrado com sucesso"
      assert html =~ "some name"
    end

    test "updates device in listing", %{conn: conn, device: device} do
      {:ok, index_live, _html} = live(conn, ~p"/devices")

      assert {:ok, form_live, _html} =
               index_live
               |> element("#devices-#{device.id} a", "Editar")
               |> render_click()
               |> follow_redirect(conn, ~p"/devices/#{device}/edit")

      assert render(form_live) =~ "Editar Dispositivo"

      assert form_live
             |> form("#device-form", device: @invalid_attrs)
             |> render_change() =~ "não pode ficar em branco"

      assert {:ok, index_live, _html} =
               form_live
               |> form("#device-form", device: @update_attrs)
               |> render_submit()
               |> follow_redirect(conn, ~p"/devices")

      html = render(index_live)
      assert html =~ "Dispositivo atualizado com sucesso"
      assert html =~ "some updated name"
    end

    test "deletes device in listing", %{conn: conn, device: device} do
      {:ok, index_live, _html} = live(conn, ~p"/devices")

      assert index_live |> element("#devices-#{device.id} a", "Excluir") |> render_click()
      refute has_element?(index_live, "#devices-#{device.id}")
    end

    test "assigns parent meter via Submeter of select and displays it on index and show", %{
      conn: conn,
      device: parent
    } do
      {:ok, form_live, _html} = live(conn, ~p"/devices/new")

      assert {:ok, index_live, _html} =
               form_live
               |> form("#device-form",
                 device: %{
                   ref: 3101,
                   name: "SM-31W Area Servico",
                   role: "consumption",
                   parent_device_id: parent.id
                 }
               )
               |> render_submit()
               |> follow_redirect(conn, ~p"/devices")

      assert render(index_live) =~ "SM-31W Area Servico"
      assert render(index_live) =~ parent.name

      created =
        Trivoltex.Energy.list_devices_with_parent()
        |> Enum.find(&(&1.ref == "3101"))

      assert created.parent_device_id == parent.id

      {:ok, _show_live, show_html} = live(conn, ~p"/devices/#{created}")
      assert show_html =~ "Submedidor de"
      assert show_html =~ parent.name
    end
  end

  describe "Show" do
    setup [:create_device]

    test "displays device", %{conn: conn, device: device} do
      {:ok, _show_live, html} = live(conn, ~p"/devices/#{device}")

      assert html =~ "Detalhes do Dispositivo"
      assert html =~ device.name
    end

    test "updates device and returns to show", %{conn: conn, device: device} do
      {:ok, show_live, _html} = live(conn, ~p"/devices/#{device}")

      assert {:ok, form_live, _} =
               show_live
               |> element("a", "Editar")
               |> render_click()
               |> follow_redirect(conn, ~p"/devices/#{device}/edit?return_to=show")

      assert render(form_live) =~ "Editar Dispositivo"

      assert form_live
             |> form("#device-form", device: @invalid_attrs)
             |> render_change() =~ "não pode ficar em branco"

      assert {:ok, show_live, _html} =
               form_live
               |> form("#device-form", device: @update_attrs)
               |> render_submit()
               |> follow_redirect(conn, ~p"/devices/#{device}")

      html = render(show_live)
      assert html =~ "Dispositivo atualizado com sucesso"
      assert html =~ "some updated name"
    end
  end
end
