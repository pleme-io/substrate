@moduledoc """
The spec held against the code, both ways: `blue run spec/check.b` says where they part, one sentence each, and ends with status 1 when they do. A law of this project alone is one more list appended in `found`.

    found #=> []
"""

use("genba", %i[checkout drift status tests_under])
use("shiyou", %i[owed promises])
use("tsukiawase", [:verdict])

@doc """
found: Every place the spec and the code part, as sentences.

    found #=> []
"""
def found()
  drift(promises, owed, tests_under(checkout))
end

test "the spec and the code agree"
  assert found == []
end

@doc """
main: Compares the fixture with its spec, and exits by what it found.
"""
def main()
  parted = found
  write_stdout(unlines(verdict(parted, owed)))
  exit_with(status(parted))
end
