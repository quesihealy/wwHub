defmodule WwHub do
  @moduledoc """
  WwHub keeps the contexts that define your domain
  and business logic.

  Contexts are also responsible for managing your data, regardless
  if it comes from the database, an external API or others.
  """

  @doc """
  Backoff (1s, 2s, 4s) between HTTP retries. Passing this to Req stops it from
  honoring `Retry-After`, which can be hours when a daily quota runs out and
  would block the whole refresh. `WwHub.Conditions` tries again later instead.
  """
  def retry_delay(attempt), do: Integer.pow(2, attempt) * 1000
end
