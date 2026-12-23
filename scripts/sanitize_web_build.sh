#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
web_build="${1:-$repo_root/build/web}"

if [[ ! -d "$web_build" ]]; then
  echo "Refusing to deploy: build/web does not exist." >&2
  exit 1
fi

find "$web_build" -type f \( -name '.env' -o -name '.env.*' \) -delete

if find "$web_build" -type f \( -name '.env' -o -name '.env.*' \) \
  -print -quit | grep -q .; then
  echo "Refusing to deploy: generated web environment asset still exists." >&2
  exit 1
fi

if rg --quiet \
  'GEMINI_API_KEY|generativelanguage[.]googleapis[.]com|STRIPE_SECRET|E2E_PASSWORD|-----BEGIN (RSA |EC )?PRIVATE KEY-----|sk_live_[A-Za-z0-9]+|whsec_[A-Za-z0-9]+' \
  "$web_build" --glob '!*.map'; then
  echo "Refusing to deploy: private credential material found in web build." >&2
  exit 1
fi

# Firebase web API keys are public application identifiers and are expected in
# the generated FirebaseOptions bundle. They are deliberately not classified
# as secrets here; access remains protected by App Check and Firebase rules.
echo "Web build sanitized: no deployable environment or private credential asset."

python3 "$script_dir/prepare_web_fonts.py" "$web_build"
python3 "$script_dir/prepare_web_release.py" "$web_build"
