import json
import os
from importlib.metadata import distributions

wanted = json.loads(os.environ["wanted"])
found = {d.metadata["Name"].lower().replace("_", "-"): d.version for d in distributions()}
wrong = {n: (v, wanted.get(n)) for n, v in found.items() if wanted.get(n) != v}

assert not wrong, f"built against locked: {wrong}"
assert {"fastapi", "pydantic", "uvicorn"} <= found.keys(), found
assert "pytest" not in found, "the runtime environment holds the dev group"
print(f"{len(found)} distributions, every one at its uv.lock version")
