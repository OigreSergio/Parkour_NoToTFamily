#!/usr/bin/env bash
# Compila l'app Flutter e la mette in `public/`, da dove Cloudflare la serve.
#
# Gira uguale su GitHub e su Cloudflare. Cloudflare non ha Flutter: in quel caso
# lo scarica dal repository ufficiale, alla versione provata dalla CI.
set -euo pipefail
VERSION=3.35.5
HERE="$(cd "$(dirname "$0")/.." && pwd)"
APP="$HERE/../mobile"
PUBLIC="$HERE/public"

if ! command -v flutter >/dev/null; then
  SDK="${TMPDIR:-/tmp}/flutter-$VERSION"
  [ -d "$SDK" ] || git clone --quiet --depth 1 --branch "$VERSION" https://github.com/flutter/flutter.git "$SDK"
  export PATH="$SDK/bin:$PATH"
fi

cd "$APP"
flutter --disable-analytics >/dev/null 2>&1 || true
flutter pub get
# --csp: niente codice generato a runtime. --no-web-resources-cdn: nessuna
# richiesta a Google. --pwa-strategy=none: niente copia vecchia dell'app tenuta
# dal browser dopo un aggiornamento.
flutter build web --release --csp --no-web-resources-cdn --pwa-strategy=none

# Si riparte da zero, tenendo solo ciò che appartiene al gateway: un file tolto
# dall'app non deve restare online.
find "$PUBLIC" -mindepth 1 -maxdepth 1 ! -name pk.css ! -name _headers -exec rm -rf {} +
cp -R build/web/. "$PUBLIC/"
find "$PUBLIC" \( -name '*.symbols' -o -name '*.map' -o -name '.last_build_id' -o -name '.DS_Store' \) -delete
node "$HERE/scripts/legal_pages.ts"
echo "App pronta: $(du -sh "$PUBLIC" | cut -f1)"
