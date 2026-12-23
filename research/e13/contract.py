"""Research interchange examples. No automatic writing, spelling rules or invented times."""


def associate(alternatives, regions):
    """External alternatives supply exact Unicode grapheme groups, including silent ones.
    Unlinked acoustic regions survive separately. Slots refer to evidence IDs, never ordinal zip.
    """
    lookup = {r["id"]: r for r in regions}
    if len(lookup) != len(regions):
        raise ValueError("duplicate evidence ID")
    output = []
    for path in alternatives:
        links = []
        used = set()
        for g in path:
            ids = g.get("ids", [])
            state = g["state"]
            if state not in (
                "observed",
                "inferred",
                "partial",
                "obscured",
                "merged",
                "absent",
                "unknown",
                "silent",
            ):
                raise ValueError(state)
            if state in ("absent", "silent", "unknown", "obscured") and ids:
                raise ValueError("unsupported timing")
            span = None
            if ids:
                spans = [lookup[i]["span"] for i in ids]
                span = [min(s[0] for s in spans), max(s[1] for s in spans)]
                used.update(ids)
            links.append(dict(**g, span=span, accepted=False))
        output.append(
            dict(groups=links, unlinked=[r["id"] for r in regions if r["id"] not in used])
        )
    return dict(regions=regions, paths=output)


def interpolate(lo, hi, weights, *, trusted):
    if not trusted or not weights or min(weights) <= 0 or hi - lo < len(weights):
        return []
    edges = [
        lo + round((hi - lo) * sum(weights[:i]) / sum(weights)) for i in range(len(weights) + 1)
    ]
    if any(a >= b for a, b in zip(edges, edges[1:])):
        return []
    return [dict(span=[a, b], basis="inferred", accepted=False) for a, b in zip(edges, edges[1:])]
