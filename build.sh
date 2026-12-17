#!/bin/bash
# Builds the apt repository in $SITE (default site/) from the Debian
# packages of shoossh's last $KEEP published releases.
#
# Each release's packages are checked against its SHA256SUMS, and each
# package's version against the release's tag. The suite is signed when
# APT_SIGNING_KEY holds an armoured GPG private key with no passphrase;
# without it the repository is unsigned, and apt refuses it unless told
# to trust it.
#
# GITHUB_TOKEN, when set, is used for GitHub's API, which allows more
# requests with it. Needs curl, python3, dpkg-deb, apt-ftparchive
# (apt-utils), and gpg to sign.
set -euo pipefail

SOURCE_REPO=${SOURCE_REPO:-shoossh/shoossh}
KEEP=${KEEP:-3}
SITE=${SITE:-site}
CACHE=${CACHE:-cache}
SUITE=stable
COMPONENT=main
ARCHS="amd64 arm64"

# Where the site is served: https://<owner>.github.io/<repo>.
repo=${GITHUB_REPOSITORY:-shoossh/shoossh-repo}
BASE_URL=${BASE_URL:-https://${repo%%/*}.github.io/${repo#*/}}

for tool in curl python3 dpkg-deb apt-ftparchive sha256sum; do
	command -v "$tool" >/dev/null || { echo "build.sh: $tool is needed" >&2; exit 1; }
done

api() {
	local auth=()
	[ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
	curl -fsSL "${auth[@]}" -H "Accept: application/vnd.github+json" "https://api.github.com/$1"
}

# The last $KEEP published releases, newest first, as lines of
# "tag name url" for each .deb and SHA256SUMS.
assets=$(api "repos/$SOURCE_REPO/releases?per_page=50" | python3 -c '
import json, re, sys
keep = int(sys.argv[1])
releases = [r for r in json.load(sys.stdin)
            if not r["draft"] and not r["prerelease"] and re.fullmatch(r"v\d+\.\d+\.\d+", r["tag_name"])]
for r in releases[:keep]:
    for a in r["assets"]:
        n = a["name"]
        if n == "SHA256SUMS" or re.fullmatch(r"[a-z0-9][a-z0-9.+-]*_[0-9][A-Za-z0-9.+~-]*_(all|amd64|arm64)\.deb", n):
            print(r["tag_name"], n, a["browser_download_url"])
' "$KEEP")
[ -n "$assets" ] || { echo "build.sh: no releases with packages in $SOURCE_REPO" >&2; exit 1; }
tags=$(echo "$assets" | awk '{print $1}' | uniq)

rm -rf "$SITE"
pool=pool/$COMPONENT/s/shoossh
mkdir -p "$SITE/$pool" "$CACHE"

for tag in $tags; do
	dir=$CACHE/$tag
	mkdir -p "$dir"
	echo "$assets" | awk -v t="$tag" '$1 == t {print $2, $3}' | while read -r name url; do
		if [ ! -s "$dir/$name" ]; then
			curl -fsSL -o "$dir/$name.part" "$url" ||
				{ echo "build.sh: couldn't download $name from $tag" >&2; exit 1; }
			mv -f "$dir/$name.part" "$dir/$name"
		fi
	done
	[ -s "$dir/SHA256SUMS" ] || { echo "build.sh: $tag has no SHA256SUMS" >&2; exit 1; }
	version=${tag#v}
	for deb in "$dir"/*.deb; do
		name=$(basename "$deb")
		# Every package must be listed, not just those that are.
		awk -v n="$name" '$2 == n || $2 == "*" n {found=1} END {exit !found}' "$dir/SHA256SUMS" ||
			{ echo "build.sh: $name isn't in $tag's SHA256SUMS" >&2; exit 1; }
		got=$(dpkg-deb -f "$deb" Version)
		[ "$got" = "$version" ] || { echo "build.sh: $name is version $got, not $version" >&2; exit 1; }
	done
	(cd "$dir" && sha256sum --quiet --strict -c --ignore-missing SHA256SUMS) ||
		{ echo "build.sh: $tag's packages don't match its SHA256SUMS" >&2; exit 1; }
	cp "$dir"/*.deb "$SITE/$pool/"
	echo "build.sh: $tag: $(cd "$dir" && ls *.deb | tr '\n' ' ')" >&2
done

cd "$SITE"
dist=dists/$SUITE
for arch in $ARCHS; do
	out=$dist/$COMPONENT/binary-$arch
	mkdir -p "$out"
	# --arch includes the packages for all architectures.
	apt-ftparchive --arch "$arch" packages "pool/$COMPONENT" > "$out/Packages"
	gzip -9n < "$out/Packages" > "$out/Packages.gz"
	[ -s "$out/Packages" ] || { echo "build.sh: no packages for $arch" >&2; exit 1; }
done
apt-ftparchive \
	-o APT::FTPArchive::Release::Origin=shoossh \
	-o APT::FTPArchive::Release::Label=shoossh \
	-o APT::FTPArchive::Release::Suite=$SUITE \
	-o APT::FTPArchive::Release::Codename=$SUITE \
	-o "APT::FTPArchive::Release::Architectures=$ARCHS" \
	-o APT::FTPArchive::Release::Components=$COMPONENT \
	-o "APT::FTPArchive::Release::Description=shoossh: SSH sign-in with Entra ID" \
	release "$dist" > Release.tmp
mv Release.tmp "$dist/Release"

signed=no
if [ -n "${APT_SIGNING_KEY:-}" ]; then
	command -v gpg >/dev/null || { echo "build.sh: gpg is needed to sign" >&2; exit 1; }
	export GNUPGHOME
	GNUPGHOME=$(mktemp -d)
	trap 'rm -rf "$GNUPGHOME"' EXIT
	printf '%s\n' "$APT_SIGNING_KEY" | gpg --batch --quiet --import
	fpr=$(gpg --batch --with-colons --list-secret-keys | awk -F: '$1 == "fpr" {print $10; exit}')
	[ -n "$fpr" ] || { echo "build.sh: APT_SIGNING_KEY holds no private key" >&2; exit 1; }
	gpg --batch --yes --pinentry-mode loopback --local-user "$fpr" --digest-algo SHA512 \
		--clearsign -o "$dist/InRelease" "$dist/Release"
	gpg --batch --yes --pinentry-mode loopback --local-user "$fpr" --digest-algo SHA512 \
		--armor --detach-sign -o "$dist/Release.gpg" "$dist/Release"
	gpg --batch --armor --export "$fpr" > shoossh-archive-keyring.asc
	signed="yes, by $fpr"
	echo "build.sh: signed by $fpr" >&2
else
	echo "build.sh: APT_SIGNING_KEY isn't set: the repository is unsigned" >&2
fi

# What's published, so a scheduled run can tell whether anything changed.
{ for tag in $tags; do echo "$tag"; done; echo "signed: $signed"; } > versions.txt

latest=$(echo "$tags" | head -1)
if [ "$signed" = no ]; then
	trust="Trusted: yes"
	key_step="<p><strong>This repository isn't signed yet.</strong> Use it only for testing: with <code>Trusted: yes</code>, apt installs whatever the server sends.</p>"
else
	# The key goes in the .sources file itself (apt 2.3.10 and later):
	# indented one space, with a blank line written as ".".
	trust="Signed-By:
$(sed -e 's/^$/./' -e 's/^/ /' shoossh-archive-keyring.asc)"
	key_step="<p>The repository's public key is in the file itself, under <code>Signed-By</code>. Its fingerprint is <code>$fpr</code>: check it against the one in shoossh's README. The same file is at <a href=\"shoossh.sources\">shoossh.sources</a>.</p>"
fi
sources="Types: deb
URIs: $BASE_URL
Suites: $SUITE
Components: $COMPONENT
$trust"
[ "$signed" = no ] || printf '%s\n' "$sources" > shoossh.sources
cat > index.html <<EOF
<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>shoossh apt repository</title>
<style>body{font-family:system-ui,sans-serif;max-width:46rem;margin:2rem auto;padding:0 1rem;line-height:1.5}pre{background:#f4f4f4;padding:.75rem;overflow-x:auto}</style>
</head>
<body>
<h1>shoossh apt repository</h1>
<p>Debian packages of <a href="https://github.com/$SOURCE_REPO">shoossh</a>, for Debian and Ubuntu on amd64 and arm64. The latest is ${latest#v}.</p>
$key_step
<pre>sudo tee /etc/apt/sources.list.d/shoossh.sources &lt;&lt;'END'
$sources
END
sudo apt update
sudo apt install shoossh-verifier   # on a server; shoossh on a client</pre>
<p>Packages: <code>shoossh</code>, <code>shoossh-verifier</code>, <code>shoossh-sudo</code>, <code>shoossh-sshd-test</code>. See the <a href="https://github.com/$SOURCE_REPO#readme">shoossh README</a>.</p>
</body>
</html>
EOF
echo "build.sh: built $SITE for $BASE_URL" >&2
