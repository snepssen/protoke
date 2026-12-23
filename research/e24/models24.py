"""Export local frozen experiment weights. No labels or song timing ship in the bundle."""
import json
import os
from pathlib import Path
import sys

import numpy as np
from sound_inputs import R

os.environ["E10_DIR"] = str(R / "runs/e10")
from acoustics18 import Models, det
from decoder21 import Overlay
from orthography22 import RULES
from lattice18 import REDUCTIONS


def forest(model):
    trees = []
    for item in model.estimators_:
        t = item.tree_
        values = t.value[:, :, 1] / t.value.sum(axis=2)
        trees.append(dict(left=t.children_left.tolist(), right=t.children_right.tolist(),
                          feature=t.feature.tolist(), threshold=t.threshold.tolist(),
                          probability=values.ravel().tolist()))
    return trees


def state(trained):
    network, mean, scale = trained
    layers = []
    for layer in network.layers[::2]:
        weight = layer.weight.detach().numpy()
        taps = weight.transpose(2, 1, 0).reshape(weight.shape[2], -1)
        layers.append(dict(input=weight.shape[1], output=weight.shape[0],
                           dilation=layer.dilation[0], taps=taps.tolist(),
                           bias=layer.bias.detach().tolist()))
    return dict(mean=mean.tolist(), scale=scale.tolist(), layers=layers)


def linear(model):
    scaler, lda = model.steps[0][1], model.steps[1][1]
    assert list(lda.classes_) == ["breath", "closure", "nasal", "noise", "vowel"]
    return dict(mean=scaler.mean_.tolist(), scale=scaler.scale_.tolist(),
                weights=lda.coef_.tolist(), bias=lda.intercept_.tolist())


def export(path, acoustic, overlay):
    data = dict(schema="protoke.e24.weights/1", state=state(acoustic.state),
                endpoint=forest(acoustic.on_off), families=[forest(x) for x in acoustic.family],
                ownership=acoustic.ownership, isolated=linear(overlay.isolated),
                temporal=linear(overlay.context), noveltyFloor=float(det),
                spelling=RULES, reductions=REDUCTIONS)
    with path.open("w") as out:
        json.dump(data, out, separators=(",", ":"), allow_nan=False)


if __name__ == "__main__":
    export(Path(sys.argv[1]), Models(), Overlay())
