#!/bin/sh
# Installs the WabiLink server, and keeps it up to date:
#
#   curl -fsSLO https://wabilink-download.wabione.com/install.sh
#   sudo sh install.sh
#
# With dnf (Fedora, RHEL and their kin) or apt (Debian, Ubuntu, Raspberry Pi OS): adds the
# repository and its signing key, then installs wabilink-server with what its optional parts
# use (ssh, the desktop server's X11 and PipeWire libraries, SVT-AV1 where the system has 2.0
# or later). The system's own updates keep it current.
#
# With neither (Arch, openSUSE, and the rest): the newest self-contained archive for this
# processor, its checksum checked, into /opt/wabilink, and a systemd unit for it under its own
# wabilink account. Nothing updates it but this: run again, it replaces the program with the
# newest. The data, in /var/lib/wabilink, is kept.
#
# Either way, run again it updates all of it, and a running server is restarted. A server installed
# here before and not running - stopped or disabled by its administrator - is left so: said, not
# started. A new install is started, at every boot from now on, and prints a one-time setup link:
# pasted into the app's "I installed one", it makes the first administrator, with nothing typed here
# (docs/settings.md, "The first run"). What the site gives is checked with gpg against WabiLink's key,
# installed first where it is missing; where it cannot be, nothing is installed.
set -eu

site="https://wabilink-download.wabione.com"
# The installed program: the package's, on the PATH; the archive's, by its full path (sudo's
# PATH need not have /usr/local/bin).
server=wabilink-server

if [ "$(id -u)" != 0 ]; then
	echo "Run it as root: sudo sh install.sh" >&2
	exit 1
fi

fetch() {
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL "$1" -o "$2"
	else
		wget -qO "$2" "$1"
	fi
}

# gpg, which checks what the package site gives against the fingerprint written into this
# script. Without it nothing could be checked - and nothing is installed unchecked: this used
# to say so and carry on, the key taken as the site gave it. Installed by the system's own
# package manager where it is missing (its packages checked by the system's own keys); where
# it cannot be, nothing is installed.
need_gpg() {
	command -v gpg >/dev/null 2>&1 && return 0
	echo "Installing gpg, to check the package site's signatures..." >&2
	if command -v dnf >/dev/null 2>&1; then
		dnf install -y gnupg2 || true
	elif command -v yum >/dev/null 2>&1; then
		yum install -y gnupg2 || true
	elif command -v apt-get >/dev/null 2>&1; then
		{ apt-get update && apt-get install -y gpg; } || true
	elif command -v zypper >/dev/null 2>&1; then
		zypper --non-interactive install gpg2 || true
	fi
	if ! command -v gpg >/dev/null 2>&1; then
		echo "gpg is not installed, and could not be: without it what the package site gives cannot be checked against WabiLink's key, so nothing was installed. Install gpg (the gnupg package), then run this again." >&2
		exit 1
	fi
}

# The list of checksums checked against the key WabiLink's packages are signed with: on its
# own, a SHA256SUMS changed along with the downloads - on the site, or on the way - vouched
# for them. The key's fingerprint is written into this script as it is published.
verify_sums() {
	signer="2C9F6909A29FC1FE2F957F7FACBA86055D3EBAD2"
	need_gpg
	fetch "$site/files/SHA256SUMS.asc" "$work/SHA256SUMS.asc" || { echo "The list of checksums has no signature on the package site; nothing was installed." >&2; exit 1; }
	fetch "$site/wabilink.asc" "$work/wabilink.asc" || { echo "The list of checksums has no signature on the package site; nothing was installed." >&2; exit 1; }
	mkdir -m 700 "$work/gnupg"
	GNUPGHOME="$work/gnupg" gpg --batch --quiet --import "$work/wabilink.asc" 2>/dev/null || true
	if ! GNUPGHOME="$work/gnupg" gpg --batch --status-fd 1 --verify "$work/SHA256SUMS.asc" "$work/SHA256SUMS" 2>/dev/null \
		| grep -q "^\[GNUPG:\] VALIDSIG .*$signer"; then
		echo "The list of checksums is not signed by WabiLink's key ($signer); nothing was installed." >&2
		exit 1
	fi
}

# The repository's key, into $1 - checked before apt or rpm are told to trust it for every
# update to come: WabiLink's key, the fingerprint written into this script as it was
# published, and no other key beside it (a file of two, apt trusts both).
fetch_key() {
	need_gpg
	fetch "$site/wabilink.asc" "$1"
	primaries="$(gpg --batch --with-colons --show-keys "$1" 2>/dev/null | awk -F: '$1 == "pub" { want = 1; next } $1 == "fpr" && want { print $10; want = 0 }')"
	if [ "$primaries" != "2C9F6909A29FC1FE2F957F7FACBA86055D3EBAD2" ]; then
		echo "The package site's key is not WabiLink's alone (2C9F6909A29FC1FE2F957F7FACBA86055D3EBAD2); nothing was installed." >&2
		rm -f "$1"
		exit 1
	fi
}

# No repository of ours for this system: the archive. It used to say "download the .tar.gz
# instead", and updating was by hand - where a folder holding two downloads unpacked neither.
archive() {
	command -v systemctl >/dev/null 2>&1 || {
		echo "The server runs as a systemd service, and this system has no systemctl." >&2
		exit 1
	}
	case "$(uname -m)" in
		x86_64 | amd64) arch=x86_64 ;;
		aarch64 | arm64) arch=aarch64 ;;
		armv7l | armv8l) arch=armv7l ;;
		*)
			echo "There is no WabiLink server for this processor ($(uname -m))." >&2
			exit 1
			;;
	esac

	# What it needs from the system besides glibc and systemd: OpenSSL 3. Nearly always there
	# already (curl uses it); installed only when it is not - pacman -S of one package on a
	# system not up to date is a partial upgrade, which Arch warns against.
	if ! { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | grep -q "libssl\.so\.3 "; then
		if command -v pacman >/dev/null 2>&1; then
			pacman -S --needed --noconfirm openssl
		elif command -v zypper >/dev/null 2>&1; then
			zypper --non-interactive install libopenssl3
		else
			echo "The server needs OpenSSL 3 (libssl.so.3), which this system does not have. Install it, then run this again." >&2
			exit 1
		fi
	fi
	# And ICU, the culture data .NET reads (SQL Server's client needs it): without it the server
	# does not start at all. Nearly always there too. openSUSE names it by its version
	# (libicu78 on Tumbleweed, libicu-suse65_1 on Leap 15): the newest it offers.
	if ! { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | grep -q "libicuuc\.so\."; then
		if command -v pacman >/dev/null 2>&1; then
			pacman -S --needed --noconfirm icu
		elif command -v zypper >/dev/null 2>&1; then
			icu="$(zypper --non-interactive --quiet search --type package 'libicu*' 2>/dev/null \
				| sed -n 's/^[^|]*| *\([^ |]*\) *|.*/\1/p' | grep -E '^libicu(-suse)?[0-9]+(_[0-9]+)?$' | sort -V | tail -n 1)"
			if [ -z "$icu" ]; then
				echo "The server needs ICU (libicuuc.so), and zypper offers no libicu package here. Install it, then run this again." >&2
				exit 1
			fi
			zypper --non-interactive install "$icu"
		else
			echo "The server needs ICU (libicuuc.so, the package libicu or icu), which this system does not have. Install it, then run this again." >&2
			exit 1
		fi
	fi

	work="$(mktemp -d)"
	trap 'rm -rf "$work"' EXIT
	# The newest, by the list of checksums every release publishes.
	fetch "$site/files/SHA256SUMS" "$work/SHA256SUMS"
	verify_sums
	name="$(grep -oE "wabilink-server-[^ ]+-linux-$arch\.tar\.gz" "$work/SHA256SUMS" | sort -V | tail -n 1)"
	if [ -z "$name" ]; then
		echo "The package site has no server for $arch just now." >&2
		exit 1
	fi
	# Nothing older than the release this script was published with, nor than the server installed
	# here: an older list of checksums, signed when it was published, checks out still, and with it
	# its older release - a site replaying one would have root install it over a newer server.
	version="$(printf '%s\n' "$name" | sed -E 's/^wabilink-server-(.+)-linux-.*$/\1/')"
	older() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]; }
	floor="1.1.36"
	case "$floor" in
		@*) ;; # not published (run from the source): no floor of its own
		*) if older "$version" "$floor"; then
			echo "The package site offers $version, older than this script's release ($floor): not installed." >&2
			exit 1
		fi ;;
	esac
	if [ -x /opt/wabilink/wabilink-server ]; then
		installed="$(/opt/wabilink/wabilink-server version 2>/dev/null | head -n 1 | tr -d '[:space:]')"
		if [ -n "$installed" ] && older "$version" "$installed"; then
			echo "The package site offers $version, older than the server installed here ($installed): not installed." >&2
			exit 1
		fi
	fi
	echo "Downloading $name..."
	fetch "$site/files/$name" "$work/$name"
	expected="$(grep "  $name\$" "$work/SHA256SUMS" | cut -d' ' -f1)"
	actual="$(sha256sum "$work/$name" | cut -d' ' -f1)"
	if [ "$expected" != "$actual" ]; then
		echo "The download is not what was published (its checksum differs); run this again." >&2
		exit 1
	fi

	# Unpacked beside the one there, then swapped in: a running server keeps the files it has
	# open until it is restarted, below.
	rm -rf /opt/wabilink.new /opt/wabilink.old
	mkdir -p /opt/wabilink.new
	tar --no-same-owner -xzf "$work/$name" -C /opt/wabilink.new --strip-components=1
	if [ -d /opt/wabilink ]; then
		mv /opt/wabilink /opt/wabilink.old
	fi
	mv /opt/wabilink.new /opt/wabilink
	rm -rf /opt/wabilink.old
	mkdir -p /usr/local/bin
	ln -sf /opt/wabilink/wabilink-server /usr/local/bin/wabilink-server
	server=/opt/wabilink/wabilink-server

	# The account, /var/lib/wabilink and the unit, enabled - written each time, so the unit is
	# the new version's. Started at the end, with the setup link printed.
	if ! /opt/wabilink/wabilink-server install-systemd --no-start > "$work/systemd.log" 2>&1; then
		cat "$work/systemd.log" >&2
		exit 1
	fi
	# Registered with WabiOne before WabiOne signed its settings: its key pinned now, as the packages
	# do at each install and update (nothing where the server is not registered, or is pinned already).
	/opt/wabilink/wabilink-server pin-wabione --installing || true

	# The desktop agent, in every desktop session, as the packages set it up: it offers the
	# session's screen to the server once this machine's desktop is turned on, and does nothing
	# until then. A running one ends itself once its program is replaced, and starts again new.
	mkdir -p /etc/systemd/user
	cat > /etc/systemd/user/wabilink-desktop-agent.service <<'EOF'
[Unit]
Description=WabiLink desktop agent
PartOf=graphical-session.target
After=graphical-session.target

[Service]
ExecStart=/opt/wabilink/wabilink-server desktop-agent
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical-session.target
EOF
	systemctl --global enable wabilink-desktop-agent.service >/dev/null 2>&1 || true
}

# Whether the server was installed here before this run, by any of the three ways: decided before anything is installed,
# for only a new install is started (and enabled at boot) at the end. One installed already and not running was stopped or
# disabled by its administrator - deliberately, or after an incident - and an update, often run unattended, must not undo
# that: it said "new" of every server not running, and enabled and started it (security review 8, SC2).
installed_already() {
	[ -e /opt/wabilink/wabilink-server ] && return 0
	if command -v rpm >/dev/null 2>&1 && rpm -q --quiet wabilink-server >/dev/null 2>&1; then
		return 0
	fi
	if command -v dpkg-query >/dev/null 2>&1; then
		case "$(dpkg-query -W -f='${Status}' wabilink-server 2>/dev/null)" in
			*" installed") return 0 ;;
		esac
	fi
	return 1
}
fresh=yes
if installed_already; then
	fresh=no
fi

if command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
	# The package needs OpenSSL 3 (libssl.so.3), which RHEL, Rocky and AlmaLinux 8 do not have (1.1 only): there dnf
	# refused it with "nothing provides libssl.so.3()(64bit)", after this had written the repository for good. Said
	# here instead, before anything is changed.
	if ! { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | grep -q "libssl\.so\.3 " \
		&& ! { command -v dnf >/dev/null 2>&1 && dnf -q repoquery --whatprovides 'libssl.so.3()(64bit)' 2>/dev/null | grep -q .; }; then
		echo "This system has no OpenSSL 3 (libssl.so.3), and its repositories offer none: WabiLink's packages need it. RHEL, Rocky Linux and AlmaLinux 8 have only OpenSSL 1.1; the packages are for 9 and later. Nothing was installed." >&2
		exit 1
	fi
	key="$(mktemp)"
	trap 'rm -f "$key"' EXIT
	fetch_key "$key"
	rpm --import "$key"
	# The repository's definition written here, its key the one just checked: the site's
	# wabilink.repo, copied as it came, could turn the signature checks off or name another key
	# to fetch, and the fingerprint checked above stood for nothing on dnf.
	install -d -m 0755 /etc/pki/rpm-gpg
	install -m 0644 "$key" /etc/pki/rpm-gpg/RPM-GPG-KEY-wabilink
	cat > /etc/yum.repos.d/wabilink.repo <<EOF
[wabilink]
name=WabiLink
baseurl=$site/rpm
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-wabilink
EOF
	# Installed already: brought up to date instead, with what the new version recommends.
	if command -v dnf >/dev/null 2>&1; then
		dnf install -y --refresh --setopt=install_weak_deps=True wabilink-server
		dnf upgrade -y --setopt=install_weak_deps=True wabilink-server
	else
		yum install -y wabilink-server
		yum update -y wabilink-server
	fi
elif command -v apt-get >/dev/null 2>&1; then
	install -d -m 0755 /etc/apt/keyrings
	key="$(mktemp)"
	trap 'rm -f "$key"' EXIT
	fetch_key "$key"
	install -m 0644 "$key" /etc/apt/keyrings/wabilink.asc
	echo "deb [signed-by=/etc/apt/keyrings/wabilink.asc] $site/deb stable main" > /etc/apt/sources.list.d/wabilink.list
	apt-get update
	apt-get install -y --install-recommends wabilink-server
else
	archive
fi

# The one-time setup link (setup-code), for the app's "I installed one": whoever has it can make themselves the server's
# first administrator, for an hour. So it is made and printed only for a person at a terminal. Unattended - a Raspberry
# Pi's first boot (cloud-init's log, /var/log/cloud-init-output.log), an EC2 instance's user data (its console output,
# which anyone allowed ec2:GetConsoleOutput reads), a pipe into a log - none is made, and this says how to get one over
# SSH, where it is printed to that person alone.
setup_link() {
	if [ -t 1 ]; then
		if ! "$server" setup-code; then
			echo
			echo "To set it up on this machine instead: sudo wabilink-server setup"
		fi
	else
		echo "No setup link was made: this ran with no terminal, and the link - the server's first administrator for whoever has it - would be left in a log. On this machine (over SSH):"
		echo "  sudo wabilink-server setup-code    # a one-time link for the app, good for an hour"
		echo "  sudo wabilink-server setup         # or the first administrator made here"
	fi
}

# The service, once the program is in place, by what was here before ($fresh, decided before anything was installed):
# - running: restarted, to load what was just installed (AV1, say);
# - installed before and not running: left as its administrator left it - stopped, and enabled at boot or not - and
#   said, with how to start it. No setup link: the server is not running to take one;
# - new: started, now and at every boot, then the one-time setup link for the app - unless the server has an
#   administrator already (a reinstall over kept data), which setup-code says.
service() {
	if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet wabilink 2>/dev/null; then
		systemctl restart wabilink
		echo "The service was running, and has been restarted."
		return 0
	fi
	echo
	if [ "$fresh" != yes ]; then
		if command -v systemctl >/dev/null 2>&1 && systemctl is-enabled --quiet wabilink 2>/dev/null; then
			echo "The service is stopped, and was left so: it starts at the next boot, or now with sudo systemctl start wabilink."
		else
			echo "The service is stopped and not started at boot, and was left so: sudo systemctl enable --now wabilink starts it, now and at every boot."
		fi
		return 0
	fi
	if command -v systemctl >/dev/null 2>&1 && systemctl enable --now wabilink >/dev/null 2>&1; then
		echo "The service is running, and starts at every boot."
	else
		echo "The service could not be started here (no systemd running?): start it with sudo systemctl enable --now wabilink, or wabilink-server run."
	fi
	echo
	setup_link
}

echo
echo "wabilink-server $("$server" version) is installed."
# The SVT-AV1 the server reads: 2.x to 4.x (libSvtAv1Enc.so.2 to .4); a newer one it does not, yet.
if { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | grep -qE "libSvtAv1Enc\.so\.[234]( |$)"; then
	echo "The remote desktop can send AV1 video (SVT-AV1 is installed)."
else
	echo "The remote desktop sends no AV1 from the CPU: this system has no SVT-AV1 2.x to 4.x. A graphics card's encoder, where there is one, still codes the screen."
fi
service
