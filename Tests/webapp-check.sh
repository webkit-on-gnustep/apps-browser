#!/bin/sh
#
# SPDX-License-Identifier: BSD-2-Clause
#
# A web app (Source/WebApp.h) starts and shows its site. It runs Browser's
# program from a bundle that has none of Browser's resources, so this fails
# when something Browser reads as it starts is looked for in the program's
# own bundle. The web app is made here, in a temporary folder, with only its
# Info-gnustep.plist; it is given Browser's programs as it starts, the way
# one is whose Browser has been updated. Then it saves its page as a picture
# (--snapshot), as in snapshot-check.sh.
#
# usage: webapp-check.sh <Browser.app's Browser>

browser=${1:?usage: webapp-check.sh <Browser.app\'s Browser>}
here=$(cd "$(dirname "$0")" && pwd)
bundle=$(cd "$(dirname "$browser")" && pwd)
dir=$(mktemp -d "${TMPDIR:-/tmp}/browser-webapp.XXXXXX") || exit 1
trap 'rm -rf "$dir"' EXIT
app=$dir/WebAppCheck.app
out=$dir/page.png

mkdir -p "$app/Resources"
cp "$bundle/Browser" "$app/WebAppCheck"
cat > "$app/Resources/Info-gnustep.plist" <<EOF
{
    CFBundleIdentifier = "org.nextbsd.webapp.webappcheck";
    CFBundleName = WebAppCheck;
    NBWebAppBrowser = "$bundle";
    NBWebAppURL = "file://$here/Fixtures/snapshot.html";
    NSExecutable = WebAppCheck;
    NSPrincipalClass = NSApplication;
}
EOF

# -BlockContent NO: see snapshot-check.sh. The time limit is for the alert
# an exception shows, which waits for a click.
timeout 120 "$app/WebAppCheck" -BlockContent NO --snapshot "$out" > "$dir/log" 2>&1
status=$?
[ -s "$out" ] || {
	cat "$dir/log"
	echo "webapp-check: no picture was written (exit status $status)"
	exit 1
}
size=$(wc -c < "$out" | tr -d ' ')
echo "webapp-check: $size bytes"
[ "$size" -gt 10000 ] || { echo "webapp-check: the picture is blank"; exit 1; }
echo "webapp-check: ok"
