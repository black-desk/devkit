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
grammar = c.CDLL(root + 'nvim/parser/vimdoc.so')
grammar.tree_sitter_vimdoc.restype = c.c_void_p
runtime.ts_parser_set_language.argtypes = [c.c_void_p, c.c_void_p]
assert runtime.ts_parser_set_language(parser, grammar.tree_sitter_vimdoc())
runtime.ts_parser_delete.argtypes = [c.c_void_p]
runtime.ts_parser_delete(parser)
PYTHON
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
