# weather: the station says tomorrow's rain

Rendered by `shinchoku road render weather.b`, never edited. Where the design is: README.md

```mermaid
flowchart LR
  classDef done fill:#2e7d32,color:#fff
  classDef assumed fill:#ef6c00,color:#fff
  classDef taken fill:#1565c0,color:#fff
  classDef ready fill:#a5d6a7,color:#000
  classDef asks fill:#fdd835,color:#000
  weather_rain["rain"]:::unknown
```

| | |
|---|---|
| goal | the station says tomorrow's rain |
| next | nothing |
| waits for the operator | nothing |
| spent; left | nothing; S |
| the end | rain |

✅ done · ⚠️ assumed · 🔵 in work · 🟢 ready · 🟡 asks the operator · ➖ waits · ❔ not known

| | step | says | by | price |
|---|---|---|---|---|
| ❔ | rain | the station says the rain of tomorrow |  | S |
