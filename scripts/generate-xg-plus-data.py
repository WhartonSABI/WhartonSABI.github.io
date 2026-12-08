"""Export constructed replay examples for the site."""

import json
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PAPER = ROOT.parent / "lab/projects/xG-plus/paper/redraft"
OUT = ROOT / "public/xg-plus/data.json"


def build_payload():
    examples = json.loads((PAPER / "simulation/replay_sim_results.json").read_text())
    if examples["synthetic_only"] is not True:
        raise ValueError("The website accepts only constructed attack paths")

    paths = []
    for case in examples["schematic_paths"]:
        if case["probabilities_are_constructed_not_fitted"] is not True:
            raise ValueError("Expected an illustrative path with chosen probabilities")
        paths.append({
            "title": case["title"],
            "ending": case["constructed_recorded_ending"],
            "steps": [
                {
                    "unit": row["unit"],
                    "leg": row["leg"],
                    "end": row["e"],
                    "shotIfEnd": row["pi"],
                    "goalIfShot": row["g"],
                    "local": row["local_goal_probability"],
                    "replay": row["cumulative_replay_probability"],
                }
                for row in case["rows"]
            ],
        })

    return {"paths": paths}


if __name__ == "__main__":
    OUT.write_text(json.dumps(build_payload(), indent=2, allow_nan=False) + "\n")
