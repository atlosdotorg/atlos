defmodule Platform.Workers.ExportWorker do
  use Oban.Worker, queue: :csv_exports, priority: 3, max_attempts: 3

  alias Platform.Exports

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"export_id" => id}}), do: Exports.run(id)
  def perform(%Oban.Job{args: %{"clean_up" => true}}), do: Exports.clean_up()
end
