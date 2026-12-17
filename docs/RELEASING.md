# Releasing Yomi

## Flow

1. Develop on a feature branch and open a PR into `dev` (`ci.yml` runs `check`).
2. Merging to `dev` triggers `dev-build.yml`, which builds a release-signed APK (`yomi-<version>-dev.<run>.apk`) and uploads it to Google Drive at `Yomi/dev/<label>/`.
3. Open a PR from `dev` into `main` and merge once `check` passes.
4. On `main` (via PR): bump `version: <version>+<code>` in `pubspec.yaml` and rename `## Unreleased` in `CHANGELOG.md` to `## <version>`.
5. Tag that commit on `main` as `v<version>-build.<code>` and push the tag.
6. `release.yml` verifies the tag, main-branch ancestry, and build number, then builds `yomi.apk` and publishes the GitHub Release.

## Tag format

Tags **must** use `v<version>-build.<code>` (for example, `v1.1.0-build.93`).
`UpdateService._parseBuildNumber` in `lib/core/services/update_service.dart` extracts the trailing `.<digits>` from the release tag to compare against the installed `versionCode`. A tag without `.<code>` parses as build `0` and breaks in-app updates.

## Drive secret

`RCLONE_CONF` (GitHub Actions secret) must contain an rclone config section with a remote named `gdrive` (Drive scope). `dev-build.yml` writes it to `$RUNNER_TEMP/rclone.conf` only for the final upload step and deletes it immediately afterward.
