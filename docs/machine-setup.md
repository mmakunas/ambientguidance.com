# Machine setup

`.capy/setup.json` prepares the Capy machines that work on this repository. It runs when a new machine or machine image is built, and it has no part in the published site.

## What it installs

The `initialize` script installs [gstack](https://github.com/garrytan/gstack), the tool that builds, reviews and ships changes here, in `~/.local/share/gstack`. It installs from gstack's `stable` channel, which carries tagged releases. gstack's `main` branch takes every merge, released or not.

The setup names no version, so each new machine or image gets the release that is current when it is built. A machine can still move on after that, at the start of a session:

- It moves to a newer release once gstack publishes one on `stable`.
- It can move to an untagged `main` build when gstack raises its supported minimum above the installed release. Setting `GSTACK_UPDATE_CHANNEL=stable` for the project makes it move to the stable release instead, as long as that release meets the new minimum.

## When setup stops with "could not confirm"

```text
setup: could not confirm that gstack <version> (<commit>) is the release tagged v<version>
```

The last step of `initialize` compares the installed commit with gstack's release tag for that version. It stops the build when they differ or when it cannot read the tag, so an unreleased gstack never reaches a new machine this way.

Take the version and commit from the error, and look the tag up in gstack's repository:

```bash
git ls-remote https://github.com/garrytan/gstack.git "refs/tags/v<version>" "refs/tags/v<version>^{}"
```

- If the commit is listed, it is the release and the build could not read the tag. Build again.
- If the commit is not listed, the installed gstack was not a release. Look further up in the build log for a line that ends in `following main`, which means the installer took `main` and gives the reason. If the reason is a failed read from gstack's repository, build again. In every other case, wait until gstack publishes its next release, then build again.

Keep the check in place. Without it, the build would pass with an unreleased gstack.

## Check the version on a machine

```bash
cat ~/.local/share/gstack/VERSION
```

To confirm that this copy is the tagged release:

```bash
cd ~/.local/share/gstack
git rev-parse HEAD
git ls-remote origin "refs/tags/v$(cat VERSION)" "refs/tags/v$(cat VERSION)^{}"
```

The commit on the first line must appear in the lines below it. If `git ls-remote` prints nothing, that version has no release tag. Do not rely on `gstack-config get update_channel` for this. It reports the channel setting, which still says `stable` on a machine that has moved to a `main` build.
