# Publishing source and IPA releases

Git stores the source history. A Git **tag** names a particular source commit,
for example `v0.2.8`. A GitHub **Release** is a page attached to that tag, with
notes and downloadable files. The IPA is uploaded as an attachment; it does not
need to be committed or stored with Git LFS. GitHub also creates source ZIP/tar
downloads automatically, but those archives are not installable apps.

[Official GitHub release guide](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository).

## First upload of this repository

Create an empty GitHub repository under your account. Do not initialize a second
README/license/history on GitHub: those files already exist here. Replace
`OWNER/REPO` in the following commands with your repository name:

```sh
git remote add origin git@github.com:OWNER/REPO.git
git push -u origin main
git push origin v0.2.8
```

The project preparation creates the local annotated `v0.2.8` tag. Confirm it with
`git show --no-patch v0.2.8` before pushing. If an `origin` already exists, inspect
`git remote -v` instead of adding it again. No remote or credentials are written
into project files. Pushing source/tags does not automatically publish an IPA.

## Upload the existing 0.2.8 package

1. Open the GitHub repository and choose **Releases → Draft a new release**.
2. Select the existing tag **v0.2.8** and title it **LocalMusic 0.2.8**.
3. Copy the notes from [releases/0.2.8.md](releases/0.2.8.md).
4. Attach these local files individually:

   - `build/releases/LocalMusic-0.2.8.ipa`
   - `build/releases/LocalMusic-0.2.8.ipa.sha256`
   - `build/releases/LocalMusic-0.2.8.manifest.json`
   - `build/releases/LocalMusic-0.2.8.validation.json`
   - `LICENSE` and `LICENSING.md` to accompany the package with its notices.

5. Mark it as a **pre-release** while the current fixes still await device
   verification, then save a draft and review the attachments. Publishing is
   a separate action. Imported artwork is not covered by the MIT grant; resolve
   its redistribution permission or replace it before a public distribution.

Do not upload the whole `build/` directory, env files, live-account reports,
original IPAs, SDKs, toolchains, firmware or raw diagnostic/API dumps.

Verify a downloaded package with:

```sh
sha256sum -c LocalMusic-0.2.8.ipa.sha256
```

The expected IPA hash is
`b3159fd5394a097334d30436e89b767822830122cace4bfa44dd8a59b44403a8`.

## Future versions

1. Update `CFBundleShortVersionString` and increment `CFBundleVersion` in
   `App/Info.plist`. Update the backlog and write `docs/releases/VERSION.md`.
2. Freeze application/assets inputs; run relevant regression tests and analysis.
   The normal full local check is `python3 tools/test_all.py`. Do not run account/live tests
   without authorization. CI's portable checks do not replace this local suite.
3. Build with `python3 tools/build.py`, then run
   `python3 tools/verify_build.py build/LocalMusic.ipa`.
4. Confirm that the build manifest's source hashes still match the source being
   tagged. Copy the exact tested IPA and its manifest to versioned filenames in
   `build/releases/`. Record its SHA256 and factual validation results there.
   Preserve existing versioned files: changing an IPA requires a new version.
5. Commit source, tests, release notes and documentation. Keep artifacts ignored.
   Create an annotated tag for that exact source commit:

   ```sh
   git tag -a vVERSION -m "LocalMusic VERSION"
   ```

6. Push that commit and tag when publication is authorized; draft a GitHub
   Release and attach only the reviewed versioned files plus license notices.
   Distinguish host checks, real network checks and actual iPhone confirmation.

The checked-in GitHub Actions workflow runs portable Python/C checks without
an SDK, signing material or account credentials. It does not build, upload or
publish releases automatically.
