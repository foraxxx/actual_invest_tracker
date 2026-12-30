#!/usr/bin/env bash
# No private key/password needed; verify the signed product against the
# public certificate pin and the stable app's manifest.
set -euo pipefail
apk="${1:?Usage: verify-stable-apk.sh APK VERSION_CODE}"
version="${2:?Missing versionCode}"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
expected="$(printf '%s' "${INVEST_TRACKER_CERT_SHA256:-}" | tr -d ':' | tr '[:upper:]' '[:lower:]')"
if [[ ! "$expected" =~ ^[0-9a-f]{64}$ || ! "$version" =~ ^[1-9][0-9]*$ ]]; then
  echo "Missing or invalid expected certificate/versionCode." >&2
  exit 1
fi
if (( version <= 133 || version > 2100000000 )) || [[ ! -f "$apk" || ! -d "$sdk" ]]; then
  echo "Invalid stable APK, SDK or versionCode." >&2
  exit 1
fi
# Use installed official Android SDK tools.
signer="$(find "$sdk/build-tools" -type f -name apksigner | sort -V | tail -n 1)"
analyzer="$sdk/cmdline-tools/latest/bin/apkanalyzer"
if [[ ! -x "$analyzer" ]]; then
  analyzer="$(find "$sdk/cmdline-tools" -type f -name apkanalyzer | sort -V | tail -n 1)"
fi
test -x "$signer" && test -x "$analyzer"
report="$("$signer" verify --print-certs "$apk")"
mapfile -t hashes < <(printf '%s\n' "$report" | awk -F': ' '/^Signer #[0-9]+ certificate SHA-256 digest: / {print tolower($2)}')
if [[ "${#hashes[@]}" -ne 1 || "${hashes[0]:-}" != "$expected" ]]; then
  echo "Release APK signer does not match the pinned certificate." >&2
  exit 1
fi

python3 - "$apk" "$version" "$analyzer" <<'PY'
import subprocess
import sys
import xml.etree.ElementTree as ET

apk, version, analyzer = sys.argv[1:]
manifest = ET.fromstring(subprocess.check_output([analyzer, "manifest", "print", apk]))
android = "{http://schemas.android.com/apk/res/android}"
package = "com.investtracker.app.stable"
label = "Invest Tracker Stable"

def need(condition, message):
    if not condition:
        raise SystemExit(message)

need(manifest.get("package") == package, "Wrong applicationId.")
need(manifest.get(android + "versionCode") == version, "Wrong versionCode.")
need(manifest.get(android + "versionName") == f"1.0.{version}", "Wrong versionName.")
need(not manifest.get(android + "sharedUserId"), "Unexpected sharedUserId.")
app = manifest.find("application")
need(app is not None, "Missing application.")
need(app.get(android + "label") == label, "Wrong stable application label.")
need(app.get(android + "debuggable") != "true", "Release APK is debuggable.")
activity = next((x for x in app.findall("activity")
                 if x.get(android + "name") == "com.investtracker.app.MainActivity"), None)
need(activity is not None and activity.get(android + "exported") == "true",
     "MainActivity is missing or inaccessible.")
widget = next((x for x in app.findall("receiver")
               if x.get(android + "name") == "com.investtracker.app.widget.PortfolioWidgetProvider"), None)
need(widget is not None and widget.get(android + "label") == label
     and widget.get(android + "exported") == "false",
     "Widget receiver/label is missing or incorrect.")
need(any(x.get(android + "name") == "android.appwidget.provider"
         for x in widget.findall("meta-data")), "Widget metadata is missing.")

authorities = []
for provider in app.findall("provider"):
    for authority in provider.get(android + "authorities", "").split(";"):
        need(authority.startswith(package + "."), "Conflicting provider authority: " + authority)
        authorities.append(authority)
need(len(authorities) == len(set(authorities)), "Duplicate providers.")
need({package + ".flutter.share_provider", package + ".flutter.image_provider",
      package + ".androidx-startup"}.issubset(authorities), "Expected providers are missing.")
for element in manifest:
    if element.tag not in ("permission", "uses-permission", "uses-permission-sdk-23"):
        continue
    name = element.get(android + "name", "")
    if name.startswith("com.investtracker.app."):
        need(name.startswith(package + "."), "Conflicting custom permission: " + name)
print(f"Verified package={package}, versionCode={version}, label={label}; "
      f"{len(authorities)} isolated provider authorities and stable widget.")
PY
printf 'Verified stable release certificate SHA-256: %s\n' "$expected"
