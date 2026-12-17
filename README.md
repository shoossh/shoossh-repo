# shoossh apt repository

An apt repository of [shoossh](https://github.com/shoossh/shoossh)'s Debian packages, served by GitHub Pages at <https://shoossh.github.io/shoossh-repo>. It's built from shoossh's published GitHub releases. Nothing is built from source here.

## Using it

**The repository isn't signed yet.** Until it is, apt only accepts it with `Trusted: yes`, which installs whatever the server sends. Use that only for testing:

```sh
sudo tee /etc/apt/sources.list.d/shoossh.sources <<'END'
Types: deb
URIs: https://shoossh.github.io/shoossh-repo
Suites: stable
Components: main
Trusted: yes
END
sudo apt update
sudo apt install shoossh-verifier   # on a server; shoossh on a client
```

Once it's signed, `Signed-By` replaces `Trusted: yes` and holds the repository's public key itself, as apt 2.3.10 and later allow, so there's no separate keyring file. The [repository's page](https://shoossh.github.io/shoossh-repo) then shows the whole file, which is also at `shoossh.sources` there. It looks like this:

```
Types: deb
URIs: https://shoossh.github.io/shoossh-repo
Suites: stable
Components: main
Signed-By:
 -----BEGIN PGP PUBLIC KEY BLOCK-----
 .
 mDMEZ...
 -----END PGP PUBLIC KEY BLOCK-----
```

Check the key's fingerprint against the one shoossh's README gives before trusting it.

## How it's built

[`.github/workflows/publish.yml`](.github/workflows/publish.yml) runs [`build.sh`](build.sh) every 6 hours, by hand, and on every push to `main`. The script:

1. takes the last 3 published releases of shoossh (drafts and pre-releases are skipped);
2. downloads their `.deb` files and checks each one against the release's `SHA256SUMS`, and its version against the tag;
3. builds the `stable` suite, `main` component, for amd64 and arm64 (`all` packages go in both) with `apt-ftparchive`;
4. signs it with the `APT_SIGNING_KEY` secret, if that's set;
5. deploys it to Pages. A scheduled run deploys only when the releases or the signing changed (`versions.txt` records both).

To build it locally: `./build.sh`, which writes `site/`. It needs `curl`, `python3`, `dpkg-deb` and `apt-ftparchive` (`apt install apt-utils`), and `gpg` to sign.

## Signing

Add a GPG private key, armoured and without a passphrase, as the Actions secret `APT_SIGNING_KEY`. Make it on your own machine:

```sh
gpg --batch --passphrase '' --quick-gen-key "shoossh apt repository" ed25519 sign 2y
gpg --armor --export-secret-keys "shoossh apt repository"   # the secret
```

The next run signs the suite, puts the public key in the page's `.sources` file and `shoossh.sources`, and publishes it on its own as `shoossh-archive-keyring.asc`.

## Limits

- Whoever has the signing key, or can change this workflow, can ship packages that subscribed servers install as root. The verifier decides SSH logins, so protect the secret and the `main` branch.
- Servers running unattended-upgrades get each release within hours of its publication.
- GitHub turns off scheduled workflows after 60 days with no activity in the repository. If that happens, run the workflow by hand or push to `main`.
- Pages allows a site of 1 GB and about 100 GB of downloads a month, so only the last 3 releases are kept.
