# Releasing a new addon version

Pushing a version tag publishes the addon: GitHub builds the zip, uploads it to
CurseForge (game version 1.60.1, WoW Forever) and makes a GitHub release with the
same zip. See `.github/workflows/release-addon.yml`.

## One-time setup

1. **CurseForge API token:** CurseForge author console → your profile → **API Tokens**
   → create one.
2. **Store it in GitHub:** the repository → **Settings → Secrets and variables → Actions →
   New repository secret**. Name `CF_API_TOKEN`, value: the token. Never put it in a file.
3. **Project ID:** shown on the CurseForge project page (About Project). It goes in the TOC as
   `## X-Curse-Project-ID: <id>`.

## Each release

1. Set the new version in `addon/PBGuildTools/PBGuildTools.toc` (`## Version:`) and
   `Core.lua` (`ns.VERSION`).
2. Add a `## <version>` section at the top of `CHANGELOG.md`. It becomes the release notes.
3. Commit and push, then tag:

   ```
   git tag v1.0.2
   git push origin v1.0.2
   ```

4. Watch it under the repository's **Actions** tab. A failed run says why (for example, the
   tag doesn't match the TOC version, or the token is missing).

The bot isn't part of this: Railway deploys it on every push to `main`.
