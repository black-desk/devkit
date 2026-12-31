#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	python3 - <<'PYTHON'
import ctypes as c
import os

root = os.environ['PREFIX'] + '/lib/devkit/lib/'
runtime = c.CDLL(root + 'libtree-sitter.so')
runtime.ts_parser_new.restype = c.c_void_p
parser = runtime.ts_parser_new()
assert parser
grammar = c.CDLL(root + 'nvim/parser/markdown.so')
grammar.tree_sitter_markdown.restype = c.c_void_p
runtime.ts_parser_set_language.argtypes = [c.c_void_p, c.c_void_p]
assert runtime.ts_parser_set_language(parser, grammar.tree_sitter_markdown())
runtime.ts_parser_delete.argtypes = [c.c_void_p]
runtime.ts_parser_delete(parser)
PYTHON
	python3 - <<'PYTHON'
import ctypes as c
import os

root = os.environ['PREFIX'] + '/lib/devkit/lib/'
runtime = c.CDLL(root + 'libtree-sitter.so')
runtime.ts_parser_new.restype = c.c_void_p
parser = runtime.ts_parser_new()
assert parser
grammar = c.CDLL(root + 'nvim/parser/markdown_inline.so')
grammar.tree_sitter_markdown_inline.restype = c.c_void_p
runtime.ts_parser_set_language.argtypes = [c.c_void_p, c.c_void_p]
assert runtime.ts_parser_set_language(parser, grammar.tree_sitter_markdown_inline())
runtime.ts_parser_delete.argtypes = [c.c_void_p]
runtime.ts_parser_delete(parser)
PYTHON
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
