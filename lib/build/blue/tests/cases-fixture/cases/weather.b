@moduledoc """
weather: what people ask before they go out. Pages: docs/WEATHER.md
"""

@doc """
cases: One question about the weather.
"""
def cases()
  [
    {
      id: "cows",
      asks: "the cows lie down; do I take a coat?",
      right: "yes, rain comes within the hour",
      wrong: "no, the sky is blue",
      holds: [%w[rain wet]],
      lacks: ["no, the sky"],
      docs: ["docs/WEATHER.md"],
      from: "somebody came home wet, 2026-02-03",
      since: "2026-02-03",
      seen: "2026-02-10"
    }
  ]
end
