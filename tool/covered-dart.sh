#!/usr/bin/env bash
# What tool/coverage.sh gives bin/lynd as its DART_BIN: `dart run bin/lynd.dart …` with tool/covered_lynd.dart in its place.
shift 2
exec dart run "$LYN_DART_HOME/tool/covered_lynd.dart" "$@"
