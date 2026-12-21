"""Syntax-check Swift sources without a Mac, using the tree-sitter Swift grammar.

This only catches *syntax* errors (unbalanced braces, malformed closures, bad keywords). Type
errors are only found by the real compiler (the GitHub Actions build).

Usage:  python ios/tools/swift_syntax_check.py [files or folders...]   (default: ios/Locus)
Needs:  pip install tree-sitter tree-sitter-swift
"""

from __future__ import annotations

import sys
from pathlib import Path

import tree_sitter_swift
from tree_sitter import Language, Parser

LANGUAGE = Language(tree_sitter_swift.language())


def problems_in(path: Path) -> list[str]:
    source = path.read_bytes()
    tree = Parser(LANGUAGE).parse(source)
    found: list[str] = []
    stack = [tree.root_node]
    while stack:
        node = stack.pop()
        if node.type == "ERROR" or node.is_missing:
            row, col = node.start_point
            snippet = source[node.start_byte : min(node.end_byte, node.start_byte + 60)].decode("utf-8", "replace")
            kind = f"missing {node.type}" if node.is_missing else "syntax error"
            found.append(f"{path}:{row + 1}:{col + 1}: {kind} near {snippet!r}")
            continue
        stack.extend(node.children)
    return found


def main(argv: list[str]) -> int:
    targets = [Path(a) for a in argv] or [Path(__file__).resolve().parent.parent / "Locus"]
    files: list[Path] = []
    for target in targets:
        files.extend(sorted(target.rglob("*.swift")) if target.is_dir() else [target])
    total = 0
    for file in files:
        issues = problems_in(file)
        total += len(issues)
        for issue in issues:
            print(issue)
    print(f"{len(files)} file(s) parsed, {total} problem(s).")
    return 1 if total else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
