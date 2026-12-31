# A release candidate for the Mac

`.github/workflows/rc.yml` builds a 2.0 candidate to try on another Mac. It
publishes nothing to the people who run a release: no store, no update, no
website. The public thing is a GitHub **prerelease** `vX.Y.Z-rc.N` holding the
Mac app's zip `Wren-RC-X.Y.Z-rc.N-macos.zip` (with its `.sha256`) and
`jeansh-agent`, the helper the app puts on a server; it is never the "latest"
release. The zip is also an artifact of the run, kept 14 days.

## Make one

```sh
git push origin <commit>:refs/heads/rc/2.0.0-rc.1
```

The branch's name is the version. One whose tag exists is refused: the next try
is `rc.2`. Take the commit from a branch, not from `main`'s head: a tag on that
very commit would have `tag.yml` take `main` for already released.

## Open it on another Mac

1. From the prerelease `vX.Y.Z-rc.N` (Releases), download
   `Wren-RC-X.Y.Z-rc.N-macos.zip` and its `.sha256`. (Or from the run's page,
   Actions › Release candidate: `Wren-RC-X.Y.Z-rc.N-macos`, unpacked.)
2. Check it: `shasum -a 256 -c Wren-RC-X.Y.Z-rc.N-macos.zip.sha256`.
3. Unzip it and move **Wren RC** to Applications.
4. Open it. It is signed ad hoc and not notarized, so macOS refuses the first
   time: System Settings › Privacy & Security › **Open Anyway**.

It stands beside an installed Wren or Jeansh, with its own settings, hosts and
keychain items; it starts empty. It takes no updates and sends no crash
reports.

The two still share what lives in your home folder rather than in the app:
`jeansh-agent` and its workspaces, on this Mac and on every server. A server
the candidate has used keeps the candidate's helper, which 1.x leaves alone.
