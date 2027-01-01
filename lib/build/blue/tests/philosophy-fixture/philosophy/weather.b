@moduledoc """
weather: why the station looks up. Long form: README.md
"""

def beliefs()
  [
    {
      id: "sky",
      says: "the sky tells the rain",
      stands: "measured",
      because: "40 days of 50, 2026-02-03",
      falls: "the next 50 days say less than 25",
      since: "2026-02-03",
      seen: "2026-02-10",
      rests: ["rain"]
    }
  ]
end

def words()
  [
    {
      id: "rain",
      says: "water that falls from a cloud",
      because: "the station's own name for it",
      apart: "dew, which does not fall",
      since: "2026-02-03",
      seen: "2026-02-10"
    }
  ]
end
