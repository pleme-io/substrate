@moduledoc """
weather: the station says tomorrow's rain. Where the design is: README.md
"""

@doc """
steps: The one step of this fixture.
"""
def steps()
  [
    {
      id: "rain",
      says: "the station says the rain of tomorrow",
      proof: "test substrate it_rains",
      serves: ["weather:sky"],
      needs: [],
      where: "substrate",
      price: "S"
    }
  ]
end
