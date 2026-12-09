defmodule ExAIS.Test.AisBits do
  @moduledoc false
  # Builds an armoured AIS payload from `{bit_width, value}` fields so tests can state
  # message layouts straight from ITU-R M.1371 instead of relying on opaque captures.
  # Negative values are written as two's complement. Returns `{payload, fill_bits}`.

  import Bitwise

  @spec build([{pos_integer(), integer()}]) :: {String.t(), 0..5}
  def build(fields) do
    bits =
      for {width, value} <- fields, into: <<>>, do: <<value &&& (1 <<< width) - 1::size(width)>>

    fill = rem(6 - rem(bit_size(bits), 6), 6)
    padded = <<bits::bitstring, 0::size(fill)>>

    payload =
      for <<char::6 <- padded>>, into: "" do
        <<if(char < 40, do: char + 48, else: char + 56)>>
      end

    {payload, fill}
  end
end
