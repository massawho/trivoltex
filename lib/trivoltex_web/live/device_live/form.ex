defmodule TrivoltexWeb.DeviceLive.Form do
  use TrivoltexWeb, :live_view

  alias Trivoltex.Energy
  alias Trivoltex.Energy.Device

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_nav={:devices}>
      <.header>
        {@page_title}
        <:subtitle>{gettext("Use this form to manage device records in your database.")}</:subtitle>
      </.header>

      <.form for={@form} id="device-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:ref]} type="number" label={gettext("Ref")} />
        <.input field={@form[:name]} type="text" label={gettext("Name")} />
        <.input field={@form[:description]} type="textarea" label={gettext("Description")} />
        <.input
          field={@form[:role]}
          type="select"
          label={gettext("Meter Role")}
          options={role_options()}
        />
        <.input
          field={@form[:parent_device_id]}
          type="select"
          label={gettext("Submeter of")}
          prompt={gettext("None (independent circuit)")}
          options={@parent_device_options}
        />
        <p class="-mt-2 mb-4 text-xs text-[var(--tv-ink-muted)]">
          {gettext(
            "Select the upstream main meter when this device monitors a sub-circuit behind it so Overview avoids double-counting and exposes it as a sub-load."
          )}
        </p>
        <.input
          field={@form[:include_in_overview]}
          type="checkbox"
          label={gettext("Include in Overview summary")}
        />
        <p class="-mt-2 mb-4 text-xs text-[var(--tv-ink-muted)]">
          {gettext(
            "Disable for isolated sub-panels or auxiliary loads that should remain visible in Telemetry without aggregating into Overview."
          )}
        </p>
        <footer>
          <.button phx-disable-with={gettext("Saving...")} variant="primary">
            {gettext("Save Device")}
          </.button>
          <.button navigate={return_path(@return_to, @device)}>{gettext("Cancel")}</.button>
        </footer>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(:return_to, return_to(params["return_to"]))
     |> apply_action(socket.assigns.live_action, params)}
  end

  defp return_to("show"), do: "show"
  defp return_to(_), do: "index"

  defp apply_action(socket, :edit, %{"id" => id}) do
    device = Energy.get_device!(id)

    socket
    |> assign(:page_title, gettext("Edit Device"))
    |> assign(:device, device)
    |> assign(:parent_device_options, parent_device_options(device.id))
    |> assign(:form, to_form(Energy.change_device(device)))
  end

  defp apply_action(socket, :new, _params) do
    device = %Device{}

    socket
    |> assign(:page_title, gettext("New Device"))
    |> assign(:device, device)
    |> assign(:parent_device_options, parent_device_options(nil))
    |> assign(:form, to_form(Energy.change_device(device)))
  end

  @impl true
  def handle_event("validate", %{"device" => device_params}, socket) do
    changeset = Energy.change_device(socket.assigns.device, device_params)
    {:noreply, assign(socket, form: to_form(changeset, action: :validate))}
  end

  def handle_event("save", %{"device" => device_params}, socket) do
    save_device(socket, socket.assigns.live_action, device_params)
  end

  defp save_device(socket, :edit, device_params) do
    case Energy.update_device(socket.assigns.device, device_params) do
      {:ok, device} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Device updated successfully"))
         |> push_navigate(to: return_path(socket.assigns.return_to, device))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp save_device(socket, :new, device_params) do
    case Energy.create_device(device_params) do
      {:ok, device} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Device created successfully"))
         |> push_navigate(to: return_path(socket.assigns.return_to, device))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp return_path("index", _device), do: ~p"/devices"
  defp return_path("show", device), do: ~p"/devices/#{device}"

  defp role_options do
    [
      {gettext("Auto-detect from readings"), :auto},
      {gettext("Bidirectional (Grid Entrance)"), :bidirectional},
      {gettext("Generation (Inverter Output)"), :generation},
      {gettext("Consumption (Load Circuit)"), :consumption}
    ]
  end

  defp parent_device_options(exclude_id) do
    exclude_id
    |> Energy.list_parent_candidates()
    |> Enum.map(fn d -> {"#{d.name} (#{d.ref})", d.id} end)
  end
end
