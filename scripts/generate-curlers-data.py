"""Export use/save win probabilities from the curling project's decision model.

Run with the curling project's Python environment. Pass its checkout as an
optional argument if it is outside the standard WSABI workspace.
"""
import json
import sys
from itertools import product
from pathlib import Path
from unittest.mock import patch

import pandas as pd

site = Path(__file__).resolve().parents[1]
project = Path(sys.argv[1]) if len(sys.argv) > 1 else site.parent / "seminar/projects/curlers"
sys.path.insert(0, str(project / "code"))
import ep_end
import ep_policy

data_path = project / "data/processed/end_level_start.csv.gz"
if not data_path.exists():
    data_path = data_path.with_suffix("")
ends = pd.read_csv(data_path, low_memory=False)
model, _, _, classes, score_map = ep_end.train_end_differential_distribution_model(ends)
quit_model, _, _ = ep_end.train_early_quit_model(ends)


def lookup_predictions(model, ranges, unpack):
    """Evaluate the existing fitted model in one batch, keyed by its inputs."""
    names = model.get_booster().feature_names
    rows = list(product(*(ranges[name] for name in names)))
    predictions = model.predict_proba(pd.DataFrame(rows, columns=names))
    table = {row: unpack(probs) for row, probs in zip(rows, predictions)}
    return lambda row, *_args, **_kwargs: table[tuple(row[name] for name in names)]


states = {}
for tenth in range(-30, 31):
    strength = tenth / 10
    ranges = {
        "EndID": range(1, 9),
        "EndsRemaining": range(8),
        "RefHasHammerStartOfEnd": (0, 1),
        "RefScoreDiffStartOfEnd": range(-10, 11),
        "PPUsedThisEnd": (-1, 0, 1),
        "RefPPAvailableBeforeEnd": (0, 1),
        "OppPPAvailableBeforeEnd": (0, 1),
        "RefBTAbilityDiff": (strength,),
    }
    end_dist = lookup_predictions(
        model, ranges, lambda p: {int(score_map[i]): float(v) for i, v in enumerate(p)}
    )
    quit_prob = lookup_predictions(quit_model, ranges, lambda p: float(p[1]))
    # The policy and its transitions run unmodified. Only the repeated XGBoost
    # calls are served from the exact predictions on this discrete input grid.
    with patch.object(ep_policy, "predict_end_differential_distribution", end_dist), \
         patch.object(ep_policy, "predict_early_quit_probability", quit_prob):
        cache = {}
        for end, diff, opp in product(range(1, 9), range(-5, 6), (0, 1)):
            values = [
                ep_policy.pp_action_value(end, diff, 1, 1, opp, use, model, classes,
                                          score_map, cache, strength, 0.1, (-10, 10), quit_model)
                for use in (1, 0)
            ]
            if any(not (-1e-6 <= value <= 1 + 1e-6) for value in values):
                raise ValueError(f"Invalid win probabilities at end {end}: {values}")
            # XGBoost class probabilities can sum to slightly above one.
            states[f"{end}|{diff}|{opp}|{tenth}"] = {
                key: round(min(1, max(0, value)), 8)
                for key, value in zip(("u", "s"), values)
            }

out = site / "public/curlers/data.json"
out.write_text(json.dumps(states, separators=(",", ":"), allow_nan=False) + "\n")
