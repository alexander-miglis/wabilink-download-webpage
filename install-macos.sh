#!/bin/bash
# Installs WabiLink on a Mac from the package site - the newest version, for this Mac's
# processor (Apple silicon or Intel), its checksum checked:
#
#   curl -fsSLO https://wabilink-download.wabione.com/install-macos.sh, then:
#   sudo bash install-macos.sh              the server, as a service
#   sudo bash install-macos.sh client       the WabiLink app, root's: its saved passwords fenced
#   bash install-macos.sh client            the WabiLink app, the person's, in Applications: not fenced
#
# The app root's - in /Library/WabiLink, root:wheel and writable by root alone all the way down, with
# /Applications/WabiLink.app a link to it - is the one whose key guard hands it the Keychain: only there can no other
# program of the account change its files, and its key to the saved passwords is open to it alone. Not in
# /Applications itself, which every administrator account may write in: another program could rename the app there
# and put a changed copy at its name. Installed by the person, the app works as ever, its key open to any program of
# the account that copies it (docs/guide/local-data.md, "The key in the macOS Keychain"; security review 8, SB1).
#
# Run again, it updates what it installed. The server's data (accounts, shares, settings)
# is kept: it is in /Library/Application Support/WabiLink, not where the program goes.
set -euo pipefail

site="https://wabilink-download.wabione.com"
what="${1:-server}"

fail() {
	echo "error: $*" >&2
	exit 1
}

# A link $2 to $1, made as root only where root's privilege is not lent to another account: the folder it goes in
# is a folder (not a link to one) and root's, and the link replaces a link there without following it (-h; BSD ln
# follows a link to a folder and makes the new link inside it, as root - /etc/sudoers.d, /etc/periodic/daily). Where
# the folder is another account's (Homebrew's /usr/local/bin on an Intel Mac), the link is left to that account, and
# the command said: made as root there, it is a link of root's in a folder that account steers (security review 9,
# BE3). False where it was not made.
root_link() { # $1 the program, $2 the link
	folder="$(dirname "$2")"
	if [ -L "$folder" ] || [ ! -d "$folder" ] || [ "$(stat -f %u "$folder")" != 0 ]; then
		echo "$folder is not root's: for $(basename "$2") there, run (as its owner, no sudo): ln -sfh '$1' '$2'"
		return 1
	fi
	ln -sfh "$1" "$2"
	[ -L "$2" ] && [ "$(readlink "$2")" = "$1" ] || { echo "$2 could not be made a link to $1: look at what is there"; return 1; }
}

# Why $1 is not root's alone - it, or a folder above it - or nothing where it is: another account's, writable by a group
# not wheel or by anyone, an ACL that allows anything (macOS's own "deny delete" entries give nothing), or a link. What the
# server's folder and /usr/local must be before root runs a program from there: on some Macs /usr/local, or a folder in it,
# is an administrator account's to change, and any program of that account could have put its own wabilink-server where
# this runs it as root (security review 11, round 2, R2-I1).
not_roots() {
	p="$1"
	while :; do
		if [ -L "$p" ]; then
			echo "$p is a link"
			return 0
		fi
		if [ -e "$p" ]; then
			read -r uid gid perm < <(stat -f '%u %g %Lp' "$p")
			if [ "$uid" != 0 ]; then
				echo "$p belongs to uid $uid, not root"
				return 0
			fi
			if [ $((8#$perm & 2)) != 0 ]; then
				echo "$p can be written by anyone"
				return 0
			fi
			if [ $((8#$perm & 16)) != 0 ] && [ "$gid" != 0 ]; then
				echo "$p can be written by group $gid"
				return 0
			fi
			if ls -lde "$p" 2>/dev/null | tail -n +2 | grep -q ' allow '; then
				echo "$p has an ACL that lets others in"
				return 0
			fi
		fi
		[ "$p" != / ] || return 0
		p="$(dirname "$p")"
	done
}

# Whether version $1 comes before $2, by their numbers.
older() {
	[ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" = "$1" ]
}

# Whether $1 - an app bundle, or the server's program - is notarized: signed with a Developer ID and
# known to Apple's notary service, as the release signs it where its signing secrets are set
# (release.yml, sign-macos). Gatekeeper accepts such a build as it is, quarantined or not, so its
# quarantine is left on and Gatekeeper checks it at its first start, as for any notarized download.
# A build that is not - signed ad hoc, as every build was before and a release without those secrets
# still is - Gatekeeper refuses while quarantined, so its quarantine is taken off, as before. (curl
# itself quarantines nothing; an archive downloaded by a browser and unpacked carries it.) spctl's
# verdict is Gatekeeper's own: "source=Notarized Developer ID", asking Apple where the ticket is not
# stapled (the server's bare programs), and so false offline - the quarantine then taken off.
notarized() {
	spctl --assess --type execute --verbose=2 "$1" 2>&1 | grep -q '^source=Notarized Developer ID$'
}
unquarantine_unless_notarized() { # $1 the folder to take the quarantine off, $2 what spctl assesses
	if notarized "$2"; then
		echo "Notarized by Apple: left to Gatekeeper as it is."
	else
		xattr -dr com.apple.quarantine "$1" 2>/dev/null || true
	fi
}

# The list of checksums checked against the key WabiLink's packages are signed with, where gpg
# is here to check it; else against its own checksum, written into this script as it was
# published with that list (only this release's list is on the site, so a script downloaded
# with it has it). On its own, a SHA256SUMS changed along with the downloads - on the site, or
# on the way - would vouch for them. The key's fingerprint and the list's checksum are written
# into this script as it is published.
verify_sums() {
	signer="2C9F6909A29FC1FE2F957F7FACBA86055D3EBAD2"
	published="a866e3c3920cdd19c8173ff3aa761b1627343bd5a1abc6ebfbb66638a1df686f"
	if ! command -v gpg >/dev/null 2>&1; then
		[ "$(shasum -a 256 "$work/SHA256SUMS" | cut -d' ' -f1)" = "$published" ] && return 0
		fail "the list of checksums is not the one published with this script, and gpg is not here to check its signature: download the script again (curl -fsSLO $site/install-macos.sh) and run it, or install gpg (brew install gnupg)"
	fi
	curl -fsSL "$site/files/SHA256SUMS.asc" -o "$work/SHA256SUMS.asc" || fail "the list of checksums has no signature on the package site"
	curl -fsSL "$site/wabilink.asc" -o "$work/wabilink.asc" || fail "the list of checksums has no signature on the package site"
	mkdir -m 700 "$work/gnupg"
	GNUPGHOME="$work/gnupg" gpg --batch --quiet --import "$work/wabilink.asc" 2>/dev/null || true
	if ! GNUPGHOME="$work/gnupg" gpg --batch --status-fd 1 --verify "$work/SHA256SUMS.asc" "$work/SHA256SUMS" 2>/dev/null \
		| grep -q "^\[GNUPG:\] VALIDSIG .*$signer"; then
		fail "the list of checksums is not signed by WabiLink's key ($signer)"
	fi
}

[ "$(uname -s)" = Darwin ] || fail "this installs WabiLink on a Mac; on Linux, $site/install.sh"
major="$(sw_vers -productVersion | cut -d. -f1)"
[ "$major" -ge 13 ] || fail "WabiLink needs macOS 13 (Ventura) or later; this Mac has $(sw_vers -productVersion)"

# Apple silicon says so even when this shell runs under Rosetta, where uname -m says x86_64.
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ]; then
	arch=arm64
else
	arch=x64
fi

case "$what" in
	server) stem=wabilink-server; kind=tar.gz ;;
	client) stem=wabilink-client; kind=zip; app="WabiLink.app" ;;
	*) fail "'$what' is not something to install: server or client" ;;
esac
if [ "$what" = server ] && [ "$(id -u)" != 0 ]; then
	fail "the server is installed as a service, which needs sudo: sudo bash install-macos.sh"
fi
# The server goes in /usr/local and runs from there as root: /usr/local root's alone first, or another account could change it
# between its unpacking and its start (install-launchd, run below as root).
if [ "$what" = server ]; then
	why="$(not_roots /usr/local)"
	[ -z "$why" ] || fail "$why: the server, run as root from /usr/local/wabilink-server, could be changed by whoever can write there. Make it root's alone (sudo chown root:wheel /usr/local && sudo chmod go-w /usr/local, an ACL removed with sudo chmod -N /usr/local) and run this again"
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The newest download of this kind, by the list of checksums every release publishes.
curl -fsSL "$site/files/SHA256SUMS" -o "$work/SHA256SUMS" || fail "the package site cannot be reached ($site)"
verify_sums
name="$(grep -oE "$stem-[^ ]+-macos-$arch\\.${kind//./\\.}" "$work/SHA256SUMS" | sort | tail -1 || true)"
[ -n "$name" ] || fail "the package site has no $stem for macOS ($arch) just now"
# Nothing older than the release this script was published with: an older list of checksums,
# signed when it was published, checks out still, and with it its older release.
floor="1.1.36"
version="$(printf '%s\n' "$name" | sed -E "s/^$stem-(.+)-macos-.*$/\1/")"
case "$floor" in
	@*) ;; # not published (run from the source): no floor
	*) if older "$version" "$floor"; then
		fail "the package site offers $version, older than this script's release ($floor): not installed"
	fi ;;
esac
# Nor older than what is installed: run again, it updates, and never goes back to a release of
# before, which a list of before, signed when it was published, would vouch for.
if [ "$what" = server ]; then
	# Asked only of a program root's alone, all through: one another account could have changed is not run as root to say
	# its version. It is replaced below all the same.
	installed=""
	if [ -e /usr/local/wabilink-server/wabilink-server ] && [ -z "$(not_roots /usr/local/wabilink-server/wabilink-server)" ] \
		&& [ -z "$(find /usr/local/wabilink-server \( ! -user 0 -o -perm -0002 -o \( -perm -0020 ! -group 0 \) \) -print -quit 2>/dev/null)" ]; then
		installed="$(/usr/local/wabilink-server/wabilink-server version 2>/dev/null || true)"
	fi
else
	installed="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "/Library/WabiLink/$app/Contents/Info.plist" 2>/dev/null \
		|| /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "/Applications/$app/Contents/Info.plist" 2>/dev/null || true)"
fi
case "$installed" in
	[0-9]*.[0-9]*.[0-9]*) if older "$version" "$installed"; then
		fail "the package site offers $version, older than $installed, installed: not installed (to go back to it, remove WabiLink first)"
	fi ;;
esac
echo "Downloading $name..."
curl -fL --progress-bar "$site/files/$name" -o "$work/$name" || fail "the download did not finish; run this again"
expected="$(grep -E "  $name\$" "$work/SHA256SUMS" | cut -d' ' -f1)"
actual="$(shasum -a 256 "$work/$name" | cut -d' ' -f1)"
[ "$expected" = "$actual" ] || fail "the download is not what was published (its checksum differs); run this again"

if [ "$what" != server ] && [ "$(id -u)" = 0 ]; then
	# Root's: made whole in a folder of root's beside where it goes, root's all through - no group but wheel, nobody
	# else, no ACL - and renamed into place; the one before moved aside first, then removed.
	home=/Library/WabiLink
	mkdir -p "$home"
	chown root:wheel "$home"
	chmod 0755 "$home"
	chmod -N "$home" 2>/dev/null || true
	new="$(mktemp -d "$home/.new.XXXXXX")"
	ditto -x -k "$work/$name" "$new"
	[ -d "$new/$app" ] || fail "the download holds no $app"
	chown -R root:wheel "$new"
	chmod -R u+rwX,go+rX,go-w "$new"
	chmod -R -N "$new" 2>/dev/null || true
	unquarantine_unless_notarized "$new/$app" "$new/$app"
	rm -rf "$home/.old"
	[ ! -e "$home/$app" ] || mv "$home/$app" "$home/.old"
	mv "$new/$app" "$home/$app"
	rm -rf "$new" "$home/.old"
	# In Applications, a link to it (Finder and Launchpad open it from there): the app the person installed there
	# before, if any, replaced.
	# Made with -h: a link put there meanwhile (Applications is every administrator's to write) is replaced, not
	# followed into a folder it leads to; and read back.
	if [ -L "/Applications/$app" ] || [ ! -e "/Applications/$app" ]; then
		rm -f "/Applications/$app"
	else
		rm -rf "/Applications/$app"
	fi
	ln -sfh "$home/$app" "/Applications/$app"
	[ -L "/Applications/$app" ] && [ "$(readlink "/Applications/$app")" = "$home/$app" ] \
		|| fail "/Applications/$app is not the link to $home/$app it was made as: look at what is there, and run this again"
	cli="$home/$app/Contents/MacOS/wabilink-cli"
	[ -L /usr/local/bin ] || mkdir -p /usr/local/bin
	echo
	echo "$app is installed, root's, in $home, and in Applications. Open it from there (or Launchpad)."
	echo "Its saved passwords are fenced: no other program of this account can change it to read them."
	echo "It never asks the Keychain about them: a Keychain question about WabiLink is another program's - Deny it."
	if root_link "$cli" /usr/local/bin/wabilink; then
		echo "The command-line client is wabilink (in /usr/local/bin): wabilink help"
	fi
	exit 0
fi

if [ "$what" != server ]; then
	# The person's: into Applications, the old one replaced - not fenced (see the top).
	[ -w /Applications ] || fail "this account cannot add apps to Applications: run it as an administrator, or with sudo"
	if [ -e "/Library/WabiLink/$app" ]; then
		fail "$app is installed root's (/Library/WabiLink): update it with sudo bash install-macos.sh client"
	fi
	rm -rf "/Applications/$app"
	ditto -x -k "$work/$name" /Applications
	unquarantine_unless_notarized "/Applications/$app" "/Applications/$app"
	echo
	echo "$app is in Applications. Open it from there (or Launchpad)."
	echo "Its saved passwords are not fenced from this account's other programs: installed this way, any of them can"
	echo "copy WabiLink and change it to read them. sudo bash install-macos.sh client installs it so they are."
	# The app brings the command-line client along: wabilink, where a bin folder can be written.
	cli="/Applications/$app/Contents/MacOS/wabilink-cli"
	if [ -x "$cli" ]; then
		if [ -d /usr/local/bin ] && [ -w /usr/local/bin ]; then
			ln -sfh "$cli" /usr/local/bin/wabilink
			echo "The command-line client is wabilink (in /usr/local/bin): wabilink help"
		else
			echo "For the command-line client as wabilink: sudo mkdir -p /usr/local/bin && sudo ln -sfh '$cli' /usr/local/bin/wabilink"
		fi
	fi
	exit 0
fi

# Whether the server is started once it is in place, decided before it is let go below: a new install is, and one
# running now. One installed here before and not running - let go (launchctl bootout) or disabled (launchctl disable)
# by its administrator, deliberately or after an incident - is left so: an update, often run unattended, must not
# start it (as install.sh, security review 8, SC2).
start_it() {
	[ -e /usr/local/wabilink-server/wabilink-server ] || return 0
	case "$(launchctl print-disabled system 2>/dev/null)" in
		*'"com.wabilink.server" => disabled'* | *'"com.wabilink.server" => true'*) return 1 ;;
	esac
	launchctl print system/com.wabilink.server >/dev/null 2>&1
}
start=no
if start_it; then
	start=yes
fi

# The server: stopped while its program is replaced - a running program's file is not
# written over - then installed as a service again, with the desktop agent.
console="$(stat -f %u /dev/console 2>/dev/null || echo 0)"
launchctl bootout system/com.wabilink.server 2>/dev/null || true
if [ "$console" != 0 ]; then
	launchctl bootout "gui/$console/com.wabilink.desktop-agent" 2>/dev/null || true
fi
rm -rf /usr/local/wabilink-server
mkdir -p /usr/local
[ -L /usr/local/bin ] || mkdir -p /usr/local/bin
tar --no-same-owner -xzf "$work/$name" -C /usr/local
unquarantine_unless_notarized /usr/local/wabilink-server /usr/local/wabilink-server/wabilink-server
root_link /usr/local/wabilink-server/wabilink-server /usr/local/bin/wabilink-server || true
if [ "$start" != yes ]; then
	/usr/local/wabilink-server/wabilink-server install-launchd --no-start
	echo
	echo "wabilink-server $(/usr/local/wabilink-server/wabilink-server version) is installed. The server was not running, and was left so - it starts at the next boot unless it is disabled: sudo launchctl bootstrap system /Library/LaunchDaemons/com.wabilink.server.plist starts it now (sudo launchctl enable system/com.wabilink.server first, where it was disabled)."
	exit 0
fi
/usr/local/wabilink-server/wabilink-server install-launchd

echo
echo "wabilink-server $(/usr/local/wabilink-server/wabilink-server version) is installed, running, and starts at every boot."
# The first run: the one-time setup link for the app's "I installed one" - unless the server has an
# administrator already (an update, or a reinstall over kept data), which setup-code says. Made and printed only for a
# person at a terminal: whoever has it can make themselves the first administrator, for an hour, and run unattended (an
# MDM's script, a pipe into a log) it would be left in a log (as install.sh, security review 7).
echo
setup_link() {
	if [ -t 1 ]; then
		/usr/local/wabilink-server/wabilink-server setup-code 2>/dev/null || echo "It is set up already. (To add an administrator here: sudo wabilink-server user add NAME --admin)"
	else
		echo "No setup link was made: this ran with no terminal, and the link - the server's first administrator for whoever has it - would be left in a log. On this Mac:"
		echo "  sudo wabilink-server setup-code    # a one-time link for the app, good for an hour"
		echo "  sudo wabilink-server setup         # or the first administrator made here"
	fi
}
setup_link
