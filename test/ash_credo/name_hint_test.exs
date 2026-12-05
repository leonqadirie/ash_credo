defmodule AshCredo.NameHintTest do
  use ExUnit.Case, async: true

  alias AshCredo.NameHint

  @names [:read, :publish, :published, :publisher]

  test "suggests the most similar of several close names" do
    assert NameHint.did_you_mean(@names, :publishd) == " Did you mean `:published`?"
  end

  test "returns an empty string when no name is close" do
    assert NameHint.did_you_mean(@names, :xyzzyqqq) == ""
    assert NameHint.did_you_mean([], :read) == ""
  end

  test "suggests a name whose similarity equals the threshold" do
    assert String.jaro_distance("abcdexyz", "abcdefgh") == 0.75
    assert NameHint.did_you_mean([:abcdefgh], :abcdexyz) == " Did you mean `:abcdefgh`?"
  end
end
