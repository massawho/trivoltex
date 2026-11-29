defmodule Trivoltex.Repo do
  use Ecto.Repo,
    otp_app: :trivoltex,
    adapter: Ecto.Adapters.Postgres
end
