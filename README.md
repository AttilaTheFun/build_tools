# build_tools

The build tools Logan's repositories share (isomer, shaker, visor, shireworks, images): Swift executables a repository
takes through [rules_swift_package_manager](https://github.com/cgrindel/rules_swift_package_manager) at a tagged
version, built from source by Bazel and cached.

**A signer's keys never go through Bazel.** Bazel's client hands its environment to its server (which repository rules
and `--action_env` can read) and, with a build event stream, to BuildBuddy. So a signing job builds `sign` in a step
with no secret in its environment, then runs the binary directly in the next, with the keys in that step's environment
alone:

```sh
# Step 1, no secrets: the binary built, and where it is. Through rules_swift_package_manager the label is
# @swiftpkg_build_tools//:sign; cquery names two files (the binary, `sign.rspm.__impl`, and a link to it), relative to
# the execution root. The binary itself, not `bazel run`'s wrapper script, which sets BUILD_WORKSPACE_DIRECTORY as
# `bazel run` does.
bazel build @swiftpkg_build_tools//:sign
echo "SIGN=$(bazel info execution_root)/$(bazel cquery --output=files @swiftpkg_build_tools//:sign 2>/dev/null | grep '__impl$' | head -1)" >> "$GITHUB_ENV"
# Step 2, the release environment's secrets in this step's env alone: the binary run directly.
"$SIGN" android --app storybook --pin <sha256> --java <java> --apksigner <apksigner.jar> --key-from-env in.apk out.apk
```

`sign` refuses `--key-from-env` when `bazel run` runs it (`BUILD_WORKSPACE_DIRECTORY` set), so the one-step form
can't be used by accident.

## sign

Signs a build with its release keys, in its CI job. Keys come from the job's environment (`--key-from-env`: a public
repository's GitHub environment secrets, each read once and unset) or from a folder on a tmpfs (`--keys`: Shireworks'
secret service), are written to a private tmpfs folder alone, are never on a command line, and are removed however the
tool ends.

- `sign android` (with `--aapt2 <the repository's aapt2>`, `--describe` and `--builds` as `sign apple`'s: its
  package, versionName, versionCode, label or `--name`, `--variant` (default Production), `"urlSchemes": []`): an APK signed with APK Signature Schemes v2 and v3 by the repository's own pinned apksigner, then
  verified as Android verifies it, and refused unless its one certificate is the pinned one. `--out <folder>` in place
  of the output path names it `<name or label>-<versionName>-android.apk` from the APK itself (with `--aapt2`);
  `--skip-missing-keys` skips, saying so as `sign apple` does, when its keystore isn't here. A keystore without a
  password needs no password secret: a missing or empty one signs with the empty password (apksigner's `pass:`).
- `sign apple` (its options below; `--ipa-kind ad-hoc,development` tries each kind in order, the first with its
  identity here and a profile for every bundle; `--skip-missing-keys` skips, saying so on standard error and in the
  job's summary, a package whose platform's keys aren't here; apple-profiles is needed for an iPhone app, and for a
  Mac app only where its entitlements need a profile): Apple apps with no Mac, by the repository's own pinned rcodesign (and rules_applecross' `dmg`). Ported
  from shireworks' tools/ci/apple_sign.sh and apple_profiles.py.
  - A Mac app's .zip (one .app at its top): Developer ID (hardened runtime, a timestamp), its Developer ID profile
    embedded and its entitlements made the profile's when there's one for it, notarized and stapled; with `--dmg
    <dmg>`, its disk image beside it (the app and an Applications link), signed, notarized and stapled too. The
    app goes to Apple first and its image after, so the app in the image carries its own ticket: without one, an app
    copied out of an image mounted with `hdiutil attach` is refused on a Mac that's offline (one copied out of an
    image opened with a double-click isn't). A Mac app
    asking for an entitlement only a profile allows (keychain groups, push, a `group.*` app group), with no profile
    for it, is refused: macOS would kill it at launch, and notarizing doesn't catch that.
  - Whatever the job's umask, every file of the app is one a Mac's other users can open: folders and executables 0755,
    other files 0644, set before it's signed and again after signing and stapling. The finished .zip, .ipa and .dmg
    are read again, and refused if anything in them isn't. The key files stay 0600. The .dmg is read as `dmg create
    --format UDZO` makes it (HFS+, zlib); one that can't be read is refused.
  - `--mac-kind development`: a Mac app's .zip signed with the Apple Development identity and its Mac development
    profile (always embedded; it names the Macs the build runs on), its entitlements made the profile's, not
    notarized and with no disk image: for an entitlement Apple provisions for development and the App Store but not
    Developer ID (Sensitive Content Analysis). Its keys are apple-development-p12 and -password, and apple-profiles.
  - An iPhone app's .ipa: its extensions, then the app, each with its own profile of `--ipa-kind` (development, the
    default, signed with the development identity; ad-hoc, app-store or enterprise, with the distribution one) and
    its entitlements made the profile's; every other piece of code with the same identity, deepest first.
  - Each app's BuildVariant is set to Production first (an app built as AdHoc stays that; `--variant <word>` sets
    another): a release has one build a platform, an Alpha until the release is published. `--app
    <App>` names outputs `<App>-<version>-<platform>.<ext>` for a Production build, and
    `<App>-<version>-<platform>-<variant>.<ext>` for any other (`Shireworks-0.44.1-ios-adhoc.ipa`); `--describe <file>` appends each output's builds.json
    line as a line of JSON, and `--builds <builds.json>` merges it into that array (an earlier line for the same file
    replaced): file, app, bundleID, platform, version, buildNumber, variant (the bundle's BuildVariant),
    commit (`--commit`, else GITHUB_SHA), executableUUID (its executable's LC_UUID, the arm64 slice of a fat one),
    size, sha256, urlSchemes where it has some, and for a Mac app's .zip `icon` (`<App>-<version>-icon.png`, the
    largest PNG in its .icns, written beside it; its disk image's line has none), as shireworks' docs/RELEASE_ASSETS.md
    has them. builds.json is written pretty-printed, its keys sorted.
  - What the build left out, stamped into the outer app just before it's signed (a build on runners that hold no
    secrets: the signing job has them): `--add-infoplist <file.json>`, a JSON object whose values are strings or
    arrays of strings, each key once, merged into its Info.plist (a key already there with another value is refused,
    and so is BuildVariant, `--variant`'s); `--add-groups <file.json>`, `{"app": [...], "keychain": [...]}`: app
    groups appended once to `com.apple.security.application-groups` (made where there's none), keychain groups
    (`<TEAM>.<group>`) appended last to `keychain-access-groups`, after the app's own (where it has none, its
    profile's `<prefix>.<bundle id>` first, so the app still saves to its own group by default). Files, never the
    command line, where another process or a step echoing it would see them. A value may hold
    `$(AppIdentifierPrefix)`, which is filled with each top-level app's chosen profile's prefix and its dot
    (`TEAM.`), as Xcode fills it, so the signing job needs no team of its own; a Mac app with no profile using it is
    refused. The groups go in before its profile is
    checked, and one the profile doesn't allow is refused. Only the outer app gets them, never its extensions, and
    nothing of their values is printed: a refusal says which file and how many, never what.
  - `--unsigned` (an experiment's, from a branch with no keys): each Apple package copied out as built, named and
    described the same way, not signed or stamped: its line's variant `AdHoc` and `"signed": false`, which Applications
    lists only in an experiment's release (`adhoc-…`). It runs no rcodesign, so it needs no `--rcodesign`.
  - Keys by their secrets' names (`--keys`, Shireworks' secret service), or from these variables (`--key-from-env`):

    | Secret | Variable | Needed for |
    | --- | --- | --- |
    | apple-developer-id-p12, -password | APPLE_DEVELOPER_ID_P12 (base64), APPLE_DEVELOPER_ID_PASSWORD | a Mac app |
    | apple-notary-key, -key-id, apple-notary-issuer | APPLE_NOTARY_KEY (the .p8's text), APPLE_NOTARY_KEY_ID, APPLE_NOTARY_ISSUER | a Mac app |
    | apple-development-p12, -password | APPLE_DEVELOPMENT_P12 (base64), APPLE_DEVELOPMENT_PASSWORD | `--ipa-kind development` |
    | apple-distribution-p12, -password | APPLE_DISTRIBUTION_P12 (base64), APPLE_DISTRIBUTION_PASSWORD | ad-hoc, app-store, enterprise |
    | apple-profiles (-2 … -20) | APPLE_PROFILES (_2 … _20): a .tar or .tar.gz of the profiles, base64 | either |

    A bundle's profile is its id's own, else the closest wildcard App ID's covering it (`com.example.*`, then `*`).
    A password-less .p12 has no password secret. A .p12 is as Keychain Access exports one (3DES): rcodesign can't
    open OpenSSL 3's default, so one re-wrapped needs `-legacy`. Needs unzip, zip, tar and openssl on PATH.

- `sign team --keys <folder> --bundle <id>`: the team of the bundle's profiles in the keys' apple-profiles, printed
  and nothing else (a build stamps the team's prefix into its Info.plist, for the shared sign-in's keychain group,
  with no team id in the repository).

## release

A release's steps in its CI job, ported from shireworks' version_from_tags.sh, check_version_line.sh,
draft_release.sh and attach_release.sh. It talks to GitHub's REST API itself (no `gh`), with the job's token
(`GH_TOKEN`, else `GITHUB_TOKEN`) and `GITHUB_REPOSITORY`; the commit is `GITHUB_SHA` unless given.

- `release version <Info.plist>… [--build-number <Info.plist>]… [--output "$GITHUB_OUTPUT"]`: the build's version,
  `MAJOR.MINOR.N`, the first Info.plist's committed line (`MAJOR.MINOR.0`) with N one past the highest of the line's
  releases and tags, or the one this commit already has. It's stamped into each Info.plist's
  CFBundleShortVersionString (and `--build-number`'s CFBundleVersion) as text, the rest of the file as it was, and
  printed (and written as `version=` to `--output`).
- `release check-line <version>`: refused (`::error::`, exit 1) when the version's line already has a production
  release: the committed line moves on first.
- `release draft <version> --kind prerelease|release --notes <notes.md> --app <App>`: the draft release `v<version>`,
  "<App> <version>", at the commit; the draft of that tag brought up to date if there is one.
- `release attach <tag> <folder>`: the folder's files attached to the release (one of the same name replaced), the
  release waited for a minute if it isn't listed yet, and `builds.json` last, each with its size and time in the log;
  `--together <n>` sends up to n of the others at once (1 unless given); a folder without it may hold only the
  proof (`proof.zip`, `proof-diff.json`).
- `release check <version> --app <App> --bundle-id <id> --kind prerelease|release --package <package>… --signed <folder>
  --downloaded <folder> [--propose]`: fails unless the draft `v<version>` holds exactly what the job signed, complete and
  for its commit, one `::error::` for each thing wrong. Nothing runs when a release is published, so what the draft holds
  is what people get.
  - `--package` (repeatable) is each package the app has: `ios.ipa`, `macos.zip`, `macos.dmg`, `android.apk`. The draft
    must hold those, `builds.json`, `SHA256SUMS`, a Mac app's icon (with `macos.zip`) and, for a release, `proof.zip`
    (`proof-diff.json` may be missing: a warning), and nothing else but a web build.
  - A web build, `<App>-<version>-web.zip`, needs no option: where the job made one the draft must hold it, the same file,
    in SHA256SUMS, with an `index.html` at its top and no `builds.json` line. A job that made none isn't asked for it, so
    one that always should looks for the file itself.
  - `--signed` is the folder `sign` wrote and `attach` sent; `--downloaded` the draft's files, just downloaded (`gh release
    download v<version> -D <folder>`). Each file is compared with the signed one, with GitHub's own checksum, with
    SHA256SUMS and with its `builds.json` line (Production, this version, commit and bundle id), and the proof must be of
    this version and commit, its tests passed.
  - Draft it as a pre-release (`release draft --kind prerelease`) whatever it is. `--propose`, for a release, marks a
    complete one a full release and looks again; one that isn't right any more is made a pre-release again. So an
    unfinished draft can't be published as the latest.

## ci-bazel

Bazel in a CI container, with Nimbus' settings for the runner: what each private repository's
`tools/ci/container_build.sh` was (nimbus, shireworks, overcast, images, github_drive carried copies). Builds in a Linux
container only. The exit status is Bazel's.

- `ci-bazel [--bazelrc <file>] <build|test|…> <bazel arguments…>` runs `bazel --bazelrc=<rc> <verb> --keep_going
  <arguments>` in the current folder (the checkout). Bazel's own options go straight through (`--noremote_upload_local_results`,
  `--compilation_mode=opt`). The log says the container's CPUs and memory before, and how long the build took and the
  container's peak memory (cgroup v2's `memory.peak`) after: what sizes CI's runners.
- `ci-bazel [--bazelrc <file>] package <folder> <bazel arguments…>` builds, then copies the targets' files into
  `<folder>`, which must be inside the checkout (its files are replaced; its folders stay): what a job signs and
  publishes. The arguments' options (words that start with `-`, each in the one-word form `--name=value`) apply to the
  build and to finding its files (`bazel info execution_root`, `bazel cquery --output=files`); the other words are the
  targets, one union for cquery.
- **The bazelrc** comes from Nimbus: the tool runs `nimbus job bazel-config` (the runner's own
  `/opt/nimbus/bin/nimbus`, nimbus#234, from Nimbus' next release) in the checkout and takes the path it prints, one
  line on standard output. Nimbus writes `.ci/downloader.cfg` and `.ci/nimbus.bazelrc` there (keep `.ci` out of git).
  The bazelrc holds `common --downloader_config=<path>`, which sends the Xcode SDK and rules_applecross' ported tools to
  the server's files (no repository pins their SHA-256), `build --config=apple_on_linux` (given twice, Bazel only
  warns), and under 8 GB of memory `build --worker_max_instances=SwiftCompile=1 --jobs=2` and
  `startup --host_jvm_args=-Xmx1g`: startup options in the file, so `--bazelrc=` is all Bazel needs. `--bazelrc <file>`
  names one instead (Nimbus' command is only asked without it).
- Like `sign`, it is built by Bazel in a step of its own, with no secret in the environment, and run directly.

## mac-vm

A step that needs macOS itself (an iPhone simulator, a Mac app on screen, an Xcode build), from a CI job on a Nimbus
runner (a Linux container): what isomer's and shaker's `.github/actions/mac_vm` did in bash, after Nimbus' own
`tools/ci/mac_vm_tests.sh`.

```sh
mac-vm --env ISOMER_PROOF=1 --out out/review --out out/junit.xml -- tools/ci/proof.sh --stage shoot --platform macos
```

- It makes an SSH key of its own, leases a macOS VM in the job's name (`nimbus job lease macos --config=xcode_27_2`,
  60 minutes, the repository and job as its label), renews it every 10 minutes while the step runs, and releases it
  however the step ends: done, failed, or stopped by SIGINT, SIGTERM or SIGHUP (a cancelled job), after which it ends
  with 128 plus the signal. Nimbus lends two macOS VMs to everyone at once, so a job holds one for as little as it can.
- The folder (`--folder`, the current one unless named: the job's checkout and what it downloaded) is copied in as a
  tar, without `.bazelrc.user` (the runner's) and `.git` (`--git` keeps it: a quick proof reads the branch's history).
  In the VM it is `~/mac-vm/<the folder's own name>`: a build can depend on the name (rules_swift_package_manager names
  a local Swift package after its folder).
- The command (the words after `--`, joined by spaces) runs in the VM's copy with `zsh -lc` (Homebrew's tools, Xcode)
  in the VM's desktop session (`launchctl asuser`: a window can show, a simulator can boot; `--no-desktop` runs over
  SSH alone), with each `--env NAME=VALUE` set.
- Each `--out` path is copied back into the folder whatever the command returned, links followed; one it didn't make
  is skipped with a warning.
- The exit status is the command's (ssh's 255 when the VM couldn't be reached; 1 when the lease or the copy failed).
- In a job with no network but Nimbus' proxy, the lease's `NIMBUS_SSH_PROXY_COMMAND` (Nimbus 0.25) takes ssh to the
  VM, with `ServerAliveInterval` keeping a quiet connection open.
- **No secret goes in.** Nimbus' VMs aren't network-locked, and `--env` values travel on ssh's command line (seen by
  `ps` on the runner and in the VM), so `--env` is for settings, never keys. The tool prints no value of the lease's or
  of `--env`.
- The lease's label is the job's `GITHUB_REPOSITORY GITHUB_JOB` (`--label` names another), so Nimbus' lease list says
  whose it is: a release job's lease reads `<owner>/<repository> release-apple`, say.
- A signal stops the tool's own `ssh` or `tar` before the lease is released. One that lands during `nimbus job lease`
  itself leaves that lease to end with its time.

## icons

An app's Icon Composer icon exactly as Xcode draws it on a Mac, in an app built in juicebox. Xcode draws such an icon on
the GPU, and juicebox's is emulated: a pixel here and there comes out a level or two off. So Xcode draws the icon once on
a Mac, its images are kept in the repository beside the icon's sources (`<App>.icon/Flattened`, in
[rules_applecross](https://github.com/apple-cross-toolchain/rules_applecross)' format), and each release build puts them in.

- `icons render <App>.icon…`, on a Mac with Xcode (a Nimbus VM through `mac-vm`; never juicebox): compiles the icon with
  Xcode's actool and writes `Flattened`: a PNG for each image Xcode drew, and `index.json`, which names the sources'
  digest and the Xcode. Again after any change to the icon, and for each new Xcode. What rules_applecross'
  tools/icon_flattened.py writes, byte for byte.
- `icons put --icon <App>.icon --actool <actool> [--catalog <Assets.xcassets>]… [--codesign "<command>"] <package>…`, on
  Linux, after the build and before `sign`: compiles the icon again with those images, by rules_applecross' actool, for
  what each package's app (.ipa, or a .zip of one app) says of itself (its platform, oldest system and devices), and puts
  the result into the package: `Assets.car`, an iPhone app's loose PNGs, a Mac app's `.icns`. Every other entry of the
  archive stays as it was.
  - The app's other asset catalogs, if it has some, are compiled into the same `Assets.car`: name each with `--catalog`.
  - `--codesign "juicebox-ci run --root -- codesign"` seals the app again, ad hoc, for one that isn't signed after (an
    iPhone app for the simulator).
  - Refused, the package left as it was: the icon's sources changed after its images were rendered; the images are another
    Xcode's than the one the app was built with; an image is missing; or anything but the icon's pixels differs from what
    Xcode made in the build (what actool makes up anew on each run aside: the images' random names, the order of the
    appearances).

## image-layer

Whether two container images made on one shared layer still agree on it: what builds in the one (an agent's container)
must find the same compilers, headers and libraries in the other (the CI image).

- `image-layer record --name <layer> --output /usr/share/image-layer/files.txt`, the last step of the layer's recipe:
  every file under `/usr`, `/etc` and `/opt` (or each `--folder`) with its mode, owner and SHA-256, and dpkg's packages
  with their versions, and which clang, gcc, ld, swift and so on PATH finds first, as text.
- `image-layer check --layer /usr/share/image-layer/files.txt --exceptions <file>`, the last step of the recipe of each
  image made on it. It fails when a file of the layer is gone or changed, when PATH finds another compiler, and when a file was added where compilers,
  linkers, pkg-config or the shell look by themselves (`/usr/include`, `/usr/lib`, `/usr/bin`, `/usr/local/bin` …).
  Additions elsewhere, such as `/opt`, are only counted.

The exceptions are a text file beside the recipe, so that a review sees every new one: a path (`*` within a name, `**`
for anything) or `package:<name>`, then its reason. A package's exception lets its files be added, never one of the
layer's be replaced. An exception nothing needed is said, not failed. Extended attributes aren't compared.

## Pinned tools

`sign` and `icons` run the repository's own pinned tools, never one they download. These are the versions they're tested with
(SHA-256 of each release asset):

| Tool | Release | linux aarch64 | linux x86_64 |
| --- | --- | --- | --- |
| rcodesign | apple-platform-rs `apple-codesign/0.29.0`, `apple-codesign-0.29.0-<arch>-unknown-linux-musl.tar.gz` | `4af92c87ddf52f5f2d1258a3b4e56c7dcb8f1b2468df744976c5f139e031961f` | `dbe85cedd8ee4217b64e9a0e4c2aef92ab8bcaaa41f20bde99781ff02e600002` |
| actool | rules_applecross `ported-tools-0.0.142`, `actool-linux-<arch>.tar.zst` | `dfd28f7a337491cd24fc99735930ce9c37f90548a2e7296d8cb9ea7c77cb8751` | `672e682ef356bcd4ba2458f2b1feebda463cef57229110001c64dd58e4ce2997` |
| dmg | rules_applecross `ported-tools-0.0.92`, `dmg-linux-<arch>.tar.zst` | `e902f3beb581aee24796084d2e2284241e35540a95230e01f5c1899ee61c4d52` | `67ee77b978b2b7b0875c9201bb9b09e5a5f716a49450bc53c804a7e2db4866b9` |

Its dependencies are version ranges (swift-crypto 3.10 up to 6, argument-parser and subprocess from their pinned
minors), so a repository's own graph resolves them.

A statically linked `sign` (rules_swift's default on Linux) writes property lists itself (PlistXML), never through
Foundation's bridging, which can't write a Bool statically linked.

## CI

Three jobs (Logan, 2026-12-12: one pre-merge, one post-merge and one release job per repository, each doing every
platform in one runner), each on Nimbus' `ci` runner (local/ci: Linux, and macOS in juicebox, AttilaTheFun/juicebox):

- `pr` (`.github/workflows/pr.yml`): a pull request's build and tests on Linux and on macOS. A fork's pull request
  has no CI: it reaches no Nimbus runner, and GitHub counts its skipped `pr` as passed. So nobody merges one directly: a
  branch of this repository carries it, and that branch's `pr` must be green.
- `main` (`main.yml`): the same for each commit on main.
- `release` (`release.yml`, by hand with a version): the tests on Linux and on macOS made the release's proof, and a
  draft release with it, which Logan releases in Reviews.

The macOS steps (in juicebox) don't fail a job until juicebox has a clean record for them (juicebox's
docs/ci-burn-down.md). Until then a release also tests on GitHub's macOS runner, whose log is the proof's macOS entry.
