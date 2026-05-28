#!/bin/bash
set -e

echo "=== Morpho Blue Oracles Security PoC ==="
echo "Commit: 7d638ad5f6d7dd1c2355b42aaca406f0531161f6"
echo ""

cd "$(dirname "$0")"

echo "Building..."
forge build --quiet 2>/dev/null

echo "Running PoC tests..."
forge test --match-contract PocTest -vv

echo ""
echo "=== All PoC tests completed ==="
echo "See FINDING.md for full analysis."
