# weather: why the station looks up

Rendered by `shinchoku why render weather.b`, never edited. Long form: README.md

```mermaid
flowchart LR
  classDef chosen fill:#1565c0,color:#fff
  classDef measured fill:#2e7d32,color:#fff
  classDef read fill:#a5d6a7,color:#000
  classDef assumed fill:#ef6c00,color:#fff
  classDef word fill:#eceff1,color:#000
  weather_sky["sky"]:::measured
  weather_rain["rain"]:::word
  weather_rain["rain"] --> weather_sky
```

## What we believe

🧭 chosen by us · 🟢 measured by us · 📖 read in a source · ⚠️ assumed, not shown yet

| | belief | says | because | falls when | |
|---|---|---|---|---|---|
| 🟢 | **sky** | the sky tells the rain | 40 days of 50, 2026-02-03 | the next 50 days say less than 25 | v1 · 2026-02-03 · seen 2026-02-10 |

## The words

| word | means | not to be taken for | held by | also called | |
|---|---|---|---|---|---|
| **rain** | water that falls from a cloud | dew, which does not fall |  |  | v1 · 2026-02-03 · seen 2026-02-10 |

## How it changed

| | day | what | now says |
|---|---|---|---|
| ➕ | 2026-02-03 | rain | water that falls from a cloud |
| ➕ | 2026-02-03 | sky | the sky tells the rain |
