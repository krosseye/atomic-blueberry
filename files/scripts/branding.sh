#!/usr/bin/env bash
set -oue pipefail

REPO=https://github.com/Krosseye/atomic-blueberry
VERSION_ID=$(. /usr/lib/os-release && echo "$VERSION_ID")

sed -i -E '/^(LOGO|IMAGE_ID|IMAGE_VERSION)=/d' /usr/lib/os-release
sed -i \
  -e 's|^NAME=.*|NAME="Atomic Blueberry"|' \
  -e "s|^PRETTY_NAME=.*|PRETTY_NAME=\"Atomic Blueberry $VERSION_ID\"|" \
  -e "s|^HOME_URL=.*|HOME_URL=\"$REPO\"|" \
  -e "s|^DOCUMENTATION_URL=.*|DOCUMENTATION_URL=\"$REPO#readme\"|" \
  -e "s|^SUPPORT_URL=.*|SUPPORT_URL=\"$REPO/issues\"|" \
  -e "s|^BUG_REPORT_URL=.*|BUG_REPORT_URL=\"$REPO/issues\"|" \
  /usr/lib/os-release

cat >>/usr/lib/os-release <<EOF
LOGO=atomic-blueberry
IMAGE_ID=atomic-blueberry
IMAGE_VERSION=$VERSION_ID.$(date -u +%Y%m%d)
EOF

gtk-update-icon-cache -f /usr/share/icons/hicolor

VAPOR_DEFAULTS=/usr/share/plasma/look-and-feel/com.valve.vapor.desktop/contents/defaults
sed -i 's/^Theme=breeze-dark$/Theme=Papirus-Dark/' "$VAPOR_DEFAULTS"
grep -qx 'Theme=Papirus-Dark' "$VAPOR_DEFAULTS"
