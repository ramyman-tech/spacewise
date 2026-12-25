#!/bin/bash
# Runs the tests with made-up data. They never read your Photos library or saved choices.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/tests
swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  $(ls Sources/*.swift | grep -v '/App.swift') Tests/*.swift -o build/tests/spacewise-tests -lsqlite3
build/tests/spacewise-tests
