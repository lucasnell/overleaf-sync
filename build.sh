#!/usr/bin/env bash
# Compile the manuscript locally into build/. Overleaf does not use this.
# Usage: ./build.sh   (requires a TeX distribution with latexmk)
set -euo pipefail
MAIN=main   # main .tex file in tex/, without the extension
cd "$(dirname "$0")/tex"
latexmk -pdf -interaction=nonstopmode -file-line-error -outdir=../build "$MAIN.tex"
echo "PDF: build/$MAIN.pdf"
