from __future__ import annotations

import argparse
import itertools
import sys
import weakref
from collections import deque

H, V = "h", "v"
TILES, TABS = "tiles", "tab-group"
DIRECTIONS = {"left": (H, 0), "right": (H, 1), "up": (V, 0), "down": (V, 1)}
LAST = -1
FIXES = frozenset({"swap", "float-target", "agent-layout", "restore"})


class Crash(Exception):
    pass


class Cancelled(Exception):
    pass


def opposite(orientation):
    return V if orientation == H else H


class Node:
    def __init__(self):
        self.children = []
        self.mru = []
        self._parent = None

    @property
    def parent(self):
        return self._parent() if self._parent else None

    def ancestors(self):
        node, seen = self, []
        while node is not None:
            if any(node is other for other in seen):
                raise Crash("infinite recursion through parents")
            seen.append(node)
            node = node.parent
        return seen

    def raise_mru(self):
        for child, parent in itertools.pairwise(self.ancestors()):
            parent.mru = [child] + [other for other in parent.mru if other is not child]

    def mru_child(self):
        return self.mru[0] if self.mru else (self.children[-1] if self.children else None)

    def index(self):
        return next(i for i, child in enumerate(self.parent.children) if child is self)

    def detach(self):
        parent = self.parent
        if parent is None:
            return None
        index = self.index()
        parent.children.pop(index)
        parent.mru = [child for child in parent.mru if child is not self]
        self._parent = None
        return parent, index

    def unbind(self):
        return self.detach() or self.crash("already unbound")

    def bind(self, parent, index=LAST):
        self.detach()
        if not legal(self, parent):
            raise Crash(f"illegal relation {type(self).__name__} in {type(parent).__name__}")
        index = len(parent.children) if index == LAST else index
        if not 0 <= index <= len(parent.children):
            raise Crash(f"insert at {index} of {len(parent.children)}")
        parent.children.insert(index, self)
        self._parent = weakref.ref(parent)
        self.raise_mru()

    def leaves(self):
        if isinstance(self, Window):
            return [self]
        return [leaf for child in self.children for leaf in child.leaves()]

    def recent_leaf(self):
        node = self
        while node is not None and not isinstance(node, Window):
            node = node.mru_child()
        return node

    def workspace(self):
        return next((node for node in self.ancestors() if isinstance(node, Workspace)), None)

    @staticmethod
    def crash(message):
        raise Crash(message)


class Window(Node):
    def __init__(self, id):
        super().__init__()
        self.id = id
        self.native = None
        self.origin = None


class Container(Node):
    def __init__(self, parent, orientation, layout, index=LAST):
        super().__init__()
        self.orientation = orientation
        self.layout = layout
        self.bind(parent, index)


class Fullscreen(Node):
    pass


class Minimized(Node):
    pass


class Workspace(Node):
    def root(self):
        roots = [child for child in self.children if isinstance(child, Container)]
        if len(roots) > 1:
            raise Crash("workspace has more than one root container")
        return roots[0] if roots else Container(self, H, TILES)

    def fullscreen(self):
        for child in self.children:
            if isinstance(child, Fullscreen):
                return child
        container = Fullscreen()
        container.bind(self)
        return container


def related(first, second):
    return any(second is node for node in first.ancestors()) or any(first is node for node in second.ancestors())


def can_swap(first, second):
    if related(first, second) or any(isinstance(node.parent, (Fullscreen, Minimized)) for node in (first, second)):
        return False
    pairs = (first, second), (second, first)
    return not any(isinstance(a, Container) and isinstance(b, Window) and isinstance(b.parent, Workspace) for a, b in pairs)


def legal(child, parent):
    if isinstance(child, Window):
        return isinstance(parent, (Workspace, Container, Fullscreen, Minimized))
    if isinstance(child, Container):
        return isinstance(parent, (Workspace, Container))
    return isinstance(child, Fullscreen) and isinstance(parent, Workspace)


class World:
    def __init__(self, windows, fixes=FIXES, flatten=True, opposite_nested=True, auto_add=False):
        self.fixes = fixes
        self.auto_add = auto_add
        self.flatten = flatten
        self.opposite_nested = opposite_nested
        self.workspace = Workspace()
        self.minimized = Minimized()
        self.windows = {}
        for id in range(1, windows + 1):
            self.open(id)

    def clone(self):
        other = World(0, self.fixes, self.flatten, self.opposite_nested, self.auto_add)

        def copy(node):
            if isinstance(node, Window):
                twin = other.windows[node.id] = Window(node.id)
                twin.native, twin.origin = node.native, node.origin
                return twin
            twin = type(node).__new__(type(node))
            Node.__init__(twin)
            twin.__dict__.update({k: v for k, v in vars(node).items() if k in ("orientation", "layout")})
            twin.children = [copy(child) for child in node.children]
            for child in twin.children:
                child._parent = weakref.ref(twin)
            twin.mru = [twin.children[next(i for i, c in enumerate(node.children) if c is child)] for child in node.mru]
            return twin

        other.workspace, other.minimized = copy(self.workspace), copy(self.minimized)
        return other

    def open(self, id):
        window = self.windows[id] = Window(id)
        parent, index = self.new_binding()
        window.bind(parent, index)
        self.refresh()

    def focusable_leaf(self, node):
        if isinstance(node, Window):
            return node
        if isinstance(node, (Fullscreen, Minimized)):
            return None
        return next((leaf for leaf in map(self.focusable_leaf, node.mru) if leaf), None)

    def new_binding(self):
        focused = self.focusable_leaf(self.workspace) if self.auto_add else None
        if focused and isinstance(focused.parent, Container) and focused.parent.layout == TABS:
            return focused.parent, LAST
        recent = self.workspace.recent_leaf()
        parent = recent.parent if recent else None
        if not isinstance(parent, Container):
            return self.workspace.root(), LAST
        if parent.layout == TILES:
            return parent, recent.index() + 1
        anchor = parent
        while isinstance(anchor.parent, Container) and anchor.parent.layout == TABS:
            anchor = anchor.parent
        if isinstance(anchor.parent, Container):
            return anchor.parent, anchor.index() + 1
        previous = self.workspace.root()
        if previous is anchor:
            previous.unbind()
            Container(self.workspace, opposite(parent.orientation), TILES, 0)
            previous.bind(self.workspace.root(), 0)
        return self.workspace.root(), LAST

    def refresh(self):
        self.flatten_tree(self.workspace.root())
        if self.opposite_nested:
            self.normalize_orientation(self.workspace.root())

    def flatten_tree(self, container):
        is_root = isinstance(container.parent, Workspace)
        only = container.children[0] if len(container.children) == 1 else None
        if only is not None and self.flatten and (isinstance(only, Container) or not is_root):
            only.unbind()
            recent = container.parent.mru_child()
            parent, index = container.unbind()
            only.bind(parent, index)
            if isinstance(only, Container):
                self.flatten_tree(only)
            if recent is not container:
                recent.raise_mru()
            else:
                only.raise_mru()
            return
        for child in list(container.children):
            if isinstance(child, Container):
                self.flatten_tree(child)
        if not container.children and not is_root:
            container.unbind()

    def normalize_orientation(self, container):
        if isinstance(container.parent, Container) and container.parent.orientation == container.orientation:
            container.orientation = opposite(container.orientation)
        for child in container.children:
            if isinstance(child, Container):
                self.normalize_orientation(child)

    def change_orientation(self, container, orientation):
        if container.orientation == orientation:
            return
        if not self.opposite_nested:
            container.orientation = orientation
            return
        for node in container.ancestors():
            if isinstance(node, Container):
                node.orientation = orientation
                orientation = opposite(orientation)

    def normalize_native(self):
        for window in self.workspace.leaves() + list(self.minimized.children):
            home = window.workspace() or self.workspace
            if window.native == "fullscreen":
                if not isinstance(window.parent, Fullscreen):
                    window.origin = window.origin or type(window.parent)
                    window.bind(home.fullscreen())
            elif window.native == "minimized":
                if not isinstance(window.parent, Minimized):
                    window.origin = window.origin or type(window.parent)
                    window.bind(self.minimized)
            elif window.origin:
                self.leave_native(window)

    def leave_native(self, window):
        origin, window.origin = window.origin, None
        if origin is Workspace:
            window.bind(self.workspace)
        else:
            window.unbind()
            parent, index = self.new_binding()
            window.bind(parent, index)

    def move_node(self, window):
        parent = window.parent
        return parent if isinstance(parent, Container) and parent.layout == TABS else window

    def closest_parent(self, window, direction, layout=None):
        orientation, positive = DIRECTIONS[direction]
        for node, parent in itertools.pairwise(window.ancestors()):
            if not isinstance(parent, Container):
                return None
            target = node.index() + (1 if positive else -1)
            if (layout in (None, parent.layout) and parent.orientation == orientation
                    and 0 <= target < len(parent.children)):
                return parent, node.index(), target
        return None

    def snapped_leaf(self, node, direction):
        orientation, positive = DIRECTIONS[direction]
        while node is not None and not isinstance(node, Window):
            if node.orientation == orientation:
                node = node.children[-1 if positive else 0] if node.children else None
            else:
                node = node.mru_child()
        return node

    def swap_nodes(self, first, second):
        if first is second:
            return
        if "swap" in self.fixes and not can_swap(first, second):
            return
        if first.parent is None or second.parent is None:
            return
        if first.index() < second.index():
            to_first, to_second = second.unbind(), first.unbind()
            second.bind(*to_second)
            first.bind(*to_first)
        else:
            to_second, to_first = first.unbind(), second.unbind()
            first.bind(*to_first)
            second.bind(*to_second)
        first.raise_mru()

    def swap_windows(self, first, second):
        nodes = self.move_node(first), self.move_node(second)
        if "swap" in self.fixes and nodes[0] is not nodes[1] and not can_swap(*nodes):
            nodes = first, second
        self.swap_nodes(*nodes)

    def stack(self, source, target):
        if source is target:
            return
        if "float-target" in self.fixes:
            if isinstance(target.parent, Workspace):
                target.bind(self.append_root())
            elif not isinstance(target.parent, Container):
                return
        parent = target.parent
        if isinstance(parent, Container) and parent.layout == TABS:
            target_index, same = target.index(), source.parent is parent
            source_index = source.index() if source.parent else None
            source.unbind()
            source.bind(parent, target_index if same and source_index < target_index else target_index + 1)
            return
        parent, index = target.unbind()
        orientation = opposite(parent.orientation) if isinstance(parent, Container) else H
        group = Container(parent, orientation, TABS, index)
        source.unbind()
        target.bind(group, 0)
        source.bind(group)

    def append_root(self):
        root = self.workspace.root()
        if not root.children or root.layout == TILES:
            return root
        root.unbind()
        Container(self.workspace, opposite(root.orientation), TILES, 0)
        root.bind(self.workspace.root(), 0)
        return self.workspace.root()

    def remove_from_stack(self, window):
        group = window.parent
        if not isinstance(group, Container) or group.layout != TABS:
            return False
        outer = group.parent
        if isinstance(outer, Container):
            window.unbind()
            if len(group.children) == 1:
                _, index = group.unbind()
                group.children[0].bind(outer, index)
                window.bind(outer, index + 1)
            else:
                window.bind(outer, group.index() + 1)
        else:
            others = [child for child in group.children if child is not window]
            orientation = group.orientation
            window.unbind()
            recent = group.mru_child()
            group.layout = TILES
            self.change_orientation(group, opposite(orientation))
            if len(others) > 1:
                nested = Container(group, orientation, TABS, 0)
                for child in others:
                    child.bind(nested)
                if recent:
                    recent.raise_mru()
            window.bind(group)
        window.raise_mru()
        return True

    def do_join(self, window, direction):
        found = self.closest_parent(window, direction)
        if not found:
            return
        parent, _, index = found
        positive = DIRECTIONS[direction][1]
        target = parent.children[index]
        if isinstance(target, Container):
            window.bind(target, 0 if positive else LAST)
            return
        _, index = target.unbind()
        joined = Container(parent, opposite(parent.orientation), TILES, index)
        window.unbind()
        target.bind(joined, 0)
        window.bind(joined, 0 if positive else LAST)

    def do_swap(self, window, direction, wrap=False):
        found = self.closest_parent(window, direction)
        back = {"left": "right", "right": "left", "up": "down", "down": "up"}[direction]
        if found:
            target = self.snapped_leaf(found[0].children[found[2]], back)
        else:
            target = self.snapped_leaf(self.workspace.root(), back) if wrap else None
        if target:
            self.swap_windows(window, target)

    def do_swap_wrap(self, window, direction):
        self.do_swap(window, direction, wrap=True)

    def do_move(self, window, direction):
        node, (orientation, positive) = self.move_node(window), DIRECTIONS[direction]
        parent = node.parent
        if not isinstance(parent, Container):
            return
        target_index = node.index() + (1 if positive else -1)
        if parent.orientation == orientation and 0 <= target_index < len(parent.children):
            sibling = parent.children[target_index]
            if isinstance(node, Container) or isinstance(sibling, Window) or sibling.layout == TABS:
                node.unbind()
                node.bind(parent, target_index)
                return
            while isinstance(sibling, Container) and sibling.orientation != orientation:
                sibling = sibling.mru_child() or Node.crash("empty container")
            if isinstance(sibling, Container):
                node.bind(sibling, 0)
            else:
                node.bind(sibling.parent, sibling.index() + 1)
            return
        for inner, outer in itertools.pairwise(node.ancestors()[1:]):
            if isinstance(outer, Container) and outer.orientation == orientation:
                node.bind(outer, inner.index() + positive)
                return
            if isinstance(outer, Workspace):
                previous = outer.root()
                previous.unbind()
                Container(outer, orientation, TILES, 0)
                previous.bind(outer.root(), 0)
                node.bind(outer.root(), positive)
                return

    def do_stack(self, window, direction):
        parent = window.parent
        if isinstance(parent, Container) and parent.layout == TABS:
            if self.remove_from_stack(window):
                self.do_move(window, direction)
            return
        found = self.closest_parent(window, direction)
        if found:
            back = {"left": "right", "right": "left", "up": "down", "down": "up"}[direction]
            target = self.snapped_leaf(found[0].children[found[2]], back)
            if target:
                self.stack(window, target)

    def do_layout(self, window, layout):
        if isinstance(window.parent, Container):
            window.parent.layout = layout

    def do_orientation(self, window, orientation):
        if isinstance(window.parent, Container):
            self.change_orientation(window.parent, orientation)

    def do_float(self, window):
        if isinstance(window.parent, Workspace):
            window.unbind()
            window.bind(*self.new_binding())
        elif isinstance(window.parent, Container):
            window.bind(self.workspace)

    def do_native(self, window, state):
        window.native = state if window.native is None else None

    def do_drop_tab(self, source, target):
        source.raise_mru()
        self.stack(source, target)

    def do_drop_swap(self, source, target, group):
        source.raise_mru()
        node = self.move_node(source) if group else source
        aim = target if group and target.parent is source.parent else self.move_node(target)
        blocked = related(node, aim) and not (isinstance(node, Window) and node.parent is aim)
        if "swap" in self.fixes:
            blocked = related(node, aim)
        if not blocked:
            self.swap_nodes(node, aim)

    def do_drop_split(self, source, target, direction):
        source.raise_mru()
        aim = self.move_node(target)
        if not related(source, aim) or source.parent is aim:
            self.split(source, aim, direction, halve=True)

    def do_agent_stack(self, source, target):
        self.stack(source, target)

    def do_agent_swap(self, source, target, group):
        self.swap_nodes(self.move_node(source) if group else source, target)

    def do_agent_place(self, source, target, direction):
        if not related(source, target):
            if self.split(source, target, direction, halve=False):
                source.raise_mru()

    def split(self, source, target, direction, halve):
        orientation, positive = DIRECTIONS[direction]
        for anchor, parent in itertools.pairwise(target.ancestors()):
            if isinstance(parent, Container) and parent.layout == TILES and parent.orientation == orientation:
                if halve:
                    source.unbind()
                    _, index = anchor.unbind()
                    nodes = [anchor, source] if positive else [source, anchor]
                    for offset, node in enumerate(nodes):
                        node.bind(parent, index + offset)
                    return True
                index = anchor.index() + positive
                if source.parent is parent and source.index() < index:
                    index -= 1
                source.bind(parent, index)
                return True
        if "float-target" in self.fixes:
            root_group = isinstance(target, Container) and isinstance(target.parent, Workspace)
            if not isinstance(target.parent, Container) and not root_group:
                return False
        source.unbind()
        parent, index = target.unbind()
        wrapper = Container(parent, orientation, TILES, index)
        for node in [target, source] if positive else [source, target]:
            node.bind(wrapper)
        return True

    def do_agent_layout(self, *listed):
        old = self.workspace.leaves()
        self.workspace.root().unbind()
        split = Container(self.workspace, H, TILES)
        for window in listed:
            window.bind(split)
        for window in old:
            if any(window is other for other in listed):
                continue
            if "agent-layout" not in self.fixes and window.parent is None:
                continue
            if window.workspace() in (None, self.workspace):
                window.bind(self.workspace.root())

    def freeze(self):
        def frozen(node):
            if isinstance(node, Window):
                return node.id, node.origin
            order = [next(i for i, other in enumerate(node.children) if other is child) for child in node.mru]
            return node.orientation, node.layout, [frozen(child) for child in node.children], order

        floating = [child.id for child in self.workspace.children if isinstance(child, Window)]
        special = [w.id for w in self.workspace.leaves() + self.minimized.children if isinstance(w.parent, (Fullscreen, Minimized))]
        return {"root": frozen(self.workspace.root()), "floating": floating,
                "special": special, "origin": {w.id: w.origin for w in self.windows.values()}}

    def restore(self, world, cancel_at=None):
        awaits = itertools.count()

        def special(window):
            if next(awaits) == cancel_at:
                raise Cancelled
            window.origin = world["origin"][window.id]
            if window.native == "fullscreen":
                window.bind(self.workspace.fullscreen())
            elif window.native == "minimized":
                window.bind(self.minimized)
            elif window.origin:
                self.leave_native(window)
            else:
                window.bind(self.workspace)

        def rebuild(frozen, parent):
            orientation, layout, children, order = frozen
            container = Container(parent, orientation, layout)
            try:
                for index, child in enumerate(children):
                    if len(child) == 2:
                        window = self.windows.get(child[0])
                        if window is None:
                            return False
                        window.origin = child[1]
                        window.bind(container, index)
                    elif not rebuild(child, container):
                        return False
                return True
            finally:
                for index in reversed(order):
                    if index < len(container.children):
                        container.children[index].raise_mru()

        for id in world["floating"]:
            if id in self.windows:
                self.windows[id].bind(self.workspace)
        for id in world["special"]:
            if id in self.windows:
                special(self.windows[id])
        previous = self.workspace.root()
        candidates = previous.leaves()
        previous.unbind()
        rebuild(world["root"], self.workspace)
        kept = self.workspace.root().leaves()
        orphans = [window for window in candidates if not any(window is other for other in kept)]
        if "restore" in self.fixes:
            for window in orphans:
                window.unbind()
                window.bind(*self.new_binding())
        for window in orphans:
            if world["origin"].get(window.id):
                special(window)
            elif "restore" not in self.fixes:
                window.unbind()
                window.bind(*self.new_binding())

    def check(self):
        problems, seen = [], {}
        pending = [self.workspace, self.minimized]
        visited = []
        while pending:
            node = pending.pop()
            if any(node is other for other in visited):
                return ["cycle in the tree"]
            visited.append(node)
            for child in node.children:
                if child.parent is not node:
                    problems.append("child with a wrong parent")
                pending.append(child)
            if isinstance(node, Window):
                seen[node.id] = seen.get(node.id, 0) + 1
            if isinstance(node, Container) and isinstance(node.parent, Container):
                if not node.children or self.flatten and len(node.children) == 1:
                    problems.append("container left unnormalized")
            if len(node.mru) != len(node.children):
                problems.append("mru out of sync")
        for id, window in self.windows.items():
            if seen.get(id, 0) != 1:
                problems.append(f"window {id} has {seen.get(id, 0)} places in the tree")
            if isinstance(window.parent, (Fullscreen, Minimized)) and window.native is None:
                problems.append(f"window {id} is stuck in the {type(window.parent).__name__.lower()} container")
            if isinstance(window.parent, (Workspace, Container)) and window.native is not None:
                problems.append(f"window {id} is {window.native} but still laid out")
        self.workspace.root()
        return problems

    def step(self, name, *args):
        getattr(self, "do_" + name)(*(self.windows[arg] if type(arg) is int else arg for arg in args))
        self.refresh()
        self.normalize_native()
        self.refresh()
        return self.check()

    def key(self):
        names = {}

        def visit(node):
            if isinstance(node, Window):
                return names.setdefault(node.id, len(names)), node.native, node.origin and node.origin.__name__
            order = tuple(next(i for i, other in enumerate(node.children) if other is child) for child in node.mru)
            children = tuple(visit(child) for child in node.children)
            return type(node).__name__, getattr(node, "orientation", ""), getattr(node, "layout", ""), children, order

        return visit(self.workspace), visit(self.minimized)

    def places(self):
        special = {w.id: type(w.parent).__name__ for w in self.windows.values() if not isinstance(w.parent, Container)}
        return self.describe(self.workspace.root()), special

    def describe(self, node=None):
        node = node or self.workspace
        if isinstance(node, Window):
            return str(node.id)
        inside = " ".join(self.describe(child) for child in node.children)
        if isinstance(node, Container):
            return f"{node.orientation}_{node.layout.replace('-', '_')}[{inside}]"
        return f"{type(node).__name__.lower()}[{inside}]"


HOTKEYS = {"join": DIRECTIONS, "swap": DIRECTIONS, "swap_wrap": DIRECTIONS, "move": DIRECTIONS, "stack": DIRECTIONS,
           "layout": (TILES, TABS), "orientation": (H, V), "native": ("fullscreen", "minimized")}


def actions(world, groups):
    ids = sorted(world.windows)
    movable = [id for id in ids if isinstance(world.windows[id].parent, (Workspace, Container))]
    tiled = [id for id in movable if isinstance(world.windows[id].parent, Container)]
    if "hotkeys" in groups:
        for name, choices in HOTKEYS.items():
            for id in ids if name == "native" else movable:
                yield from ((name, id, choice) for choice in choices)
        yield from (("float", id) for id in movable)
    if "drag" in groups:
        for source, target in itertools.permutations(tiled, 2):
            yield "drop_tab", source, target
            yield from (("drop_swap", source, target, group) for group in (False, True))
            yield from (("drop_split", source, target, direction) for direction in DIRECTIONS)
    if "agent" in groups:
        for source, target in itertools.permutations(ids, 2):
            yield "agent_stack", source, target
            yield from (("agent_swap", source, target, group) for group in (False, True))
            yield from (("agent_place", source, target, direction) for direction in DIRECTIONS)
        for count in range(1, len(ids) + 1):
            yield from (("agent_layout", *listed) for listed in itertools.combinations(ids, count))


def replay(trace, windows, **options):
    world = World(windows, **options)
    for action in trace:
        problems = world.step(*action)
        if problems:
            raise Crash("; ".join(problems))
    return world


def explore(windows, depth, groups, **options):
    start = World(windows, **options)
    seen, frontier, failures, transitions = {start.key()}, deque([((), start)]), {}, 0
    while frontier:
        trace, origin = frontier.popleft()
        before = origin.describe()
        for action in list(actions(origin, groups)):
            world = origin.clone()
            transitions += 1
            try:
                problems = world.step(*action)
            except Crash as error:
                problems = [str(error)]
            except RecursionError:
                problems = ["infinite recursion"]
            if problems:
                failures.setdefault((action[0], problems[0]), (*trace, f"{before} ->", action))
                continue
            key = world.key()
            if key not in seen:
                seen.add(key)
                if depth is None or len(trace) + 1 < depth:
                    frontier.append(((*trace, action), world))
    return len(seen), transitions, failures


def explore_restore(windows, **options):
    failures, checked = {}, 0
    setups = [()] + [(action,) for action in actions(World(windows), {"hotkeys"})]
    setups += [(*first, second) for first in setups[1:] for second in actions(replay(first, windows), {"hotkeys"})]
    for trace in setups:
        source = replay(trace, windows, **options)
        frozen = source.freeze()
        native = {window.id: window.native for window in source.windows.values()}
        for order in itertools.permutations(range(1, windows + 1)):
            for normal in [None, *range(1, windows + 1)]:
                if normal is not None and not native[normal]:
                    continue
                for cancel in [None, *range(2 * windows)]:
                    checked += 1
                    world = World(0, **options)
                    states = {**native, normal: None} if normal else native
                    problems = []
                    try:
                        for position, id in enumerate(order):
                            window = world.windows[id] = Window(id)
                            window.native = states[id]
                            window.bind(*world.new_binding())
                            try:
                                world.restore(frozen, cancel if position == windows - 1 else None)
                            except Cancelled:
                                pass
                        world.refresh()
                        world.normalize_native()
                        world.refresh()
                        problems = world.check()
                        if not problems and cancel is None and normal is None and world.places() != source.places():
                            problems = ["a full restore changed the layout"]
                    except Crash as error:
                        problems = [str(error)]
                    if problems:
                        failures.setdefault(problems[0], (trace, f"arrive {order}", f"left native state: {normal}", f"cancelled at await {cancel}"))
    return checked, failures


def report(title, failures):
    for problem, trace in failures.items():
        print(f"  {title}: {problem}")
        for step in trace:
            print(f"    {step}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--windows", type=int, default=3)
    parser.add_argument("--depth", type=int, default=4)
    parser.add_argument("--groups", default="hotkeys,drag,agent")
    parser.add_argument("--part", choices=("normalized", "raw", "restore", "all"), default="all")
    parser.add_argument("--without-fixes", action="store_true")
    parser.add_argument("--closure", action="store_true")
    parser.add_argument("--auto-add", action="store_true")
    args = parser.parse_args()
    fixes = frozenset() if args.without_fixes else FIXES
    failed = False
    parts = {"normalized": True, "raw": False}
    for nested in [value for name, value in parts.items() if args.part in (name, "all")]:
        states, transitions, failures = explore(
            args.windows, None if args.closure else args.depth, set(args.groups.split(",")),
            fixes=fixes, flatten=nested, opposite_nested=nested, auto_add=args.auto_add)
        print(f"tree normalization={nested}: {states} states, {transitions} transitions, {len(failures)} failures")
        report("tree", failures)
        failed |= bool(failures)
    if args.part in ("restore", "all"):
        checked, failures = explore_restore(args.windows, fixes=fixes, auto_add=args.auto_add)
        print(f"restore: {checked} runs, {len(failures)} failures")
        report("restore", failures)
        failed |= bool(failures)
    sys.exit(failed)


if __name__ == "__main__":
    main()
