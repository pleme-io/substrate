@moduledoc """
shiyou (仕様): what the fixture keeps and what it owes.

    owed #=> []
"""

@doc """
promises: What the fixture keeps.

    promises[0][:name] #=> "it rains"
"""
def promises()
  [{name: "it rains", says: "rain falls"}]
end

@doc """
owed: What the fixture has not built.

    owed #=> []
"""
def owed()
  []
end
