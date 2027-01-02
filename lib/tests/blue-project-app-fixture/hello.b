@moduledoc """
hello: the app a blue project builds in substrate's blue-project test; it writes one line.

    unlines(["hello"]) #=> "hello\n"
"""

@doc """
main: Prints a greeting.
"""
def main()
  write_stdout(unlines(["hello"]))
end
