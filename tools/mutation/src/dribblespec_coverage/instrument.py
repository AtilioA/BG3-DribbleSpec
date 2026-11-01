"""Build a line-preserving coverage chunk: a probe `__C.L(id)` before every statement of a Lua file."""

from dataclasses import dataclass

from tree_sitter import Node

from dribblespec_mutate.instrument import _PARSER, SourceError, _walk

PREFIX = "local __C = Mods.Dribbles.Coverage.Runtime; "
# Statements that run no code of their own get no probe.
UNPROBED = ("comment", "empty_statement", "label_statement")

__all__ = ["Instrumented", "SourceError", "instrument"]


@dataclass
class Instrumented:
    chunk: str
    probes: list[tuple[int, int]]  # (probe id, start line) per statement, in id order


def _is_statement(node: Node) -> bool:
    return (node.is_named and node.parent is not None and node.parent.type in ("block", "chunk")
            and node.type not in UNPROBED)


def instrument(source: bytes, first_id: int = 1) -> Instrumented:
    """Return the chunk and its probes (ids from first_id); line numbers match the source."""
    try:
        source.decode("utf-8")
    except UnicodeDecodeError as e:
        raise SourceError(f"not valid UTF-8 at byte {e.start}") from None
    source = source.removeprefix(b"\xef\xbb\xbf")
    root = _PARSER.parse(source).root_node
    if root.has_error:
        bad = [n for n in _walk(root) if n.is_error or n.is_missing][-1]
        row, col = bad.start_point
        raise SourceError(f"syntax error at line {row + 1}, column {col + 1}")
    reserved = next((n for n in _walk(root) if n.type == "identifier" and n.text.startswith(b"__C")), None)
    if reserved is not None:
        row, col = reserved.start_point
        raise SourceError(f"identifier {reserved.text.decode()} at line {row + 1}, column {col + 1} uses the reserved prefix __C")

    # Statements in source order; tree-sitter walks pre-order, so an outer statement comes before its inner ones.
    statements = [n for n in _walk(root) if _is_statement(n)]
    probes = [(first_id + i, n.start_point[0] + 1) for i, n in enumerate(statements)]
    out, pos = [PREFIX], 0
    for (probe, _), node in zip(probes, statements):
        out.append(source[pos : node.start_byte].decode())
        out.append(f"__C.L({probe}); ")
        pos = node.start_byte
    out.append(source[pos:].decode())
    return Instrumented("".join(out), probes)
