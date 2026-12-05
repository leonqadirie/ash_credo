defmodule AshCredo.NameHint do
  @moduledoc "Shared \"Did you mean\" suggestion for checks that report an unknown name."

  @similarity_threshold 0.75

  @doc """
  Returns a ` Did you mean `:name`?` suffix naming the entry of
  `known_names` most similar to `target_name`, or `""` when no entry
  reaches a jaro distance of #{@similarity_threshold}. A check appends
  the suffix to its issue message.
  """
  @spec did_you_mean([atom()], atom()) :: String.t()
  def did_you_mean(known_names, target_name) when is_list(known_names) and is_atom(target_name) do
    target = Atom.to_string(target_name)

    known_names
    |> Enum.map(&{&1, String.jaro_distance(target, Atom.to_string(&1))})
    |> Enum.filter(fn {_name, score} -> score >= @similarity_threshold end)
    |> case do
      [] ->
        ""

      candidates ->
        {name, _score} = Enum.max_by(candidates, &elem(&1, 1))
        " Did you mean `#{inspect(name)}`?"
    end
  end
end
