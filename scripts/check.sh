#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
swiftc -o "$check_dir/AppCleanerChecks" Sources/AppCleaner/ApplicationCatalog.swift Tests/CoreChecks.swift
"$check_dir/AppCleanerChecks"
