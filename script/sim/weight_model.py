from __future__ import annotations

import random
import sys

import z3

FLOOR = 80
MAX_TILES = 5


def total_of(items):
    return sum(items[1:], items[0])


def spread(weights, total):
    delta = (total - total_of(weights)) / len(weights)
    return [weight + delta for weight in weights]


def lowest(first, second):
    return z3.If(first < second, first, second)


def above(value):
    return z3.If(value > 0, value, 0)


def clamped(solver, weights, total):
    count = len(weights)
    shifted = spread(weights, total)
    floor = lowest(z3.RealVal(FLOOR), total / count)
    surplus = [above(weight - floor) for weight in shifted]
    scale = z3.FreshReal("scale")
    has_surplus = total_of(surplus) > 0
    solver.add(z3.Implies(has_surplus, scale * total_of(surplus) == total - floor * count))
    solver.add(z3.Implies(z3.Not(has_surplus), scale == 0))
    needs_clamp = z3.Or([weight < floor for weight in shifted])
    result = [z3.If(needs_clamp, floor + extra * scale, weight) for weight, extra in zip(shifted, surplus)]
    return result, floor


def find(name, solver, terms):
    result = solver.check()
    if result != z3.sat:
        print(f"  {name}: {result}")
        return False
    model = solver.model()
    values = {key: [float(model.eval(term, True).as_fraction()) for term in value] for key, value in terms.items()}
    print(f"  {name}: {values}")
    return True


def prove(name, solver, claim):
    solver.push()
    solver.add(z3.Not(claim))
    solver.set("timeout", 20000)
    result = solver.check()
    solver.pop()
    print(f"  {name}: {'proved' if result == z3.unsat else result}")
    return result == z3.unsat


def settled(solver, weights, total):
    solver.add(*(weight >= FLOOR for weight in weights), total_of(weights) == total)


def counterexamples():
    print("even spread, starting from a valid 1920x1080 layout")
    found = []

    solver = z3.Solver()
    pair = z3.Reals("a b")
    settled(solver, pair, z3.RealVal(1920))
    opened = spread([*pair, total_of(pair) / 2], z3.RealVal(1920))
    solver.add(z3.Or([weight < 0 for weight in opened]))
    found.append(find("open a window", solver, {"before": pair, "after": opened}))

    solver = z3.Solver()
    settled(solver, pair, z3.RealVal(1920))
    flipped = spread(pair, z3.RealVal(1055))
    solver.add(z3.Or([weight < 0 for weight in flipped]))
    found.append(find("switch to vertical", solver, {"before": pair, "after": flipped}))

    solver = z3.Solver()
    settled(solver, pair, z3.RealVal(3840))
    smaller = spread(pair, z3.RealVal(1512))
    solver.add(z3.Or([weight < 0 for weight in smaller]))
    found.append(find("move to a smaller display", solver, {"before": pair, "after": smaller}))
    return all(found)


def layout_proofs():
    ok = True
    for count in range(1, MAX_TILES + 1):
        weights, total = z3.Reals(" ".join(f"w{i}" for i in range(count))), z3.Real("total")
        weights = list(weights)
        print(f"clamped spread, {count} tiles, any weights")
        solver = z3.Solver()
        solver.add(total >= 0)
        result, floor = clamped(solver, weights, total)
        ok &= prove("every tile keeps the floor", solver, z3.And([weight >= floor for weight in result]))
        ok &= prove("tiles fill the container exactly", solver, total_of(result) == total)
        ok &= prove("valid layouts are left alone", solver, z3.Implies(
            z3.And([weight >= floor for weight in spread(weights, total)]),
            z3.And([after == before for after, before in zip(result, spread(weights, total))])))
    return ok


def resize_proofs():
    ok = True
    for siblings in range(1, MAX_TILES):
        node, requested = z3.Reals("node requested")
        others = [z3.Real(f"s{i}") for i in range(siblings)]
        floors = [lowest(weight, z3.RealVal(FLOOR)) for weight in [node, *others]]
        lower = floors[0] - node
        upper = (others[0] - floors[1]) * siblings
        for weight, floor in zip(others[1:], floors[2:]):
            upper = lowest(upper, (weight - floor) * siblings)
        diff = lowest(z3.If(requested > lower, requested, lower), upper)
        after = [node + diff, *(weight - diff / siblings for weight in others)]
        solver = z3.Solver()
        print(f"mouse and command resize, {siblings} siblings")
        ok &= prove("no tile shrinks below the floor", solver, z3.And([a >= b for a, b in zip(after, floors)]))
        ok &= prove("the total is unchanged", solver, total_of(after) == node + total_of(others))
    return ok


def spread_floats(weights, total):
    count = len(weights)
    delta = (total - sum(weights)) / count
    shifted = [weight + delta for weight in weights]
    floor = min(float(FLOOR), total / count)
    if all(weight >= floor for weight in shifted):
        return shifted
    surplus = [max(weight - floor, 0.0) for weight in shifted]
    if sum(surplus) <= 0:
        return [total / count] * count
    scale = (total - floor * count) / sum(surplus)
    return [floor + extra * scale for extra in surplus]


def float_check(runs=200_000):
    source = random.Random(1)
    for _ in range(runs):
        weights = [source.choice((1.0, source.uniform(1, 4000), source.uniform(-500, 500))) for _ in range(source.randint(1, 12))]
        total = source.choice((0.0, source.uniform(0, 300), source.uniform(300, 5000)))
        once = spread_floats(weights, total)
        twice = spread_floats(once, total)
        floor = min(float(FLOOR), total / len(weights))
        assert all(weight >= floor - 1e-6 for weight in once), (weights, total)
        assert abs(sum(once) - total) < 1e-6, (weights, total)
        assert all(abs(a - b) < 1e-6 for a, b in zip(once, twice)), (weights, total)
    print(f"floating point: {runs} random layouts keep the floor, the total and settle after one pass")


if __name__ == "__main__":
    results = [counterexamples(), layout_proofs(), resize_proofs()]
    float_check()
    sys.exit(not all(results))
