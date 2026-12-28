#!/bin/sh
# Writes what the notes site's pages load to examples/web_app/dist: the stylesheet,
# blood-web's browser runtime (blood-dom.js) and the counter island built for wasm32.
# Run it from anywhere; it needs `blood`, Clang with wasm-ld, and curl.
set -eu

# The blood-web commit package.lock pins. blood-dom.js must come from the same commit as the
# `web` package the island and the server are built with.
BLOOD_WEB_REV=c5a040364734a80a847bca44cd63f6c66fcfdd15

cd "$(dirname "$0")/../.."
dist=examples/web_app/dist
mkdir -p "$dist"
cp examples/web_app/static/app.css "$dist/app.css"
curl -fsSL "https://raw.githubusercontent.com/anomalyco/blood-web/$BLOOD_WEB_REV/js/blood-dom.min.js" -o "$dist/blood-dom.js"
blood build web_counter.root -o "$dist/counter.wasm" --emit cdylib --target wasm32-unknown-unknown --opt z
echo "wrote $dist"
