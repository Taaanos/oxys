# Install Oxys

Install Oxys on an Apple silicon Mac running macOS 27 or later.

> [!NOTE]
> Oxys is not signed with an Apple Developer ID and is not notarized by Apple. Because macOS attaches a quarantine attribute to browser downloads, Gatekeeper blocks the app on first launch until you verify the download and remove that attribute once.

## Install with Homebrew

Homebrew installs without setting the browser quarantine attribute:

```sh
brew install --cask taaanos/tap/oxys
```

The cask lives in [Taaanos/homebrew-tap](https://github.com/Taaanos/homebrew-tap) and verifies the archive's SHA-256 checksum. To also verify the cryptographic release signature, follow [Check the download](#check-the-download).

## Install from GitHub Releases

1. Download `Oxys.zip` from [GitHub Releases](https://github.com/Taaanos/oxys/releases).
2. Verify the release signature by following [Check the download](#check-the-download).
3. Unzip `Oxys.zip` and move `Oxys.app` into `/Applications`.
4. Remove the quarantine attribute using one of these methods:

   **Terminal (fastest):**

   ```sh
   xattr -dr com.apple.quarantine /Applications/Oxys.app
   ```

   **System Settings:**

   1. Open Oxys. When macOS warns that it cannot verify the app, click **Done**.
   2. Open **System Settings > Privacy & Security**.
   3. Scroll to the Oxys notice and click **Open Anyway**.
   4. Authenticate and click **Open Anyway** again.

Removing the quarantine attribute clears the Gatekeeper flag without modifying `Oxys.app`. You only need to do this once per download.

## Check the download

Each release includes an `Oxys.zip.sig` signature created with the Taaanos release key. A `.sha256` checksum confirms the download is intact, while the signature confirms who built it. Verify the signature before removing quarantine:

1. Download `Oxys.zip`, `Oxys.zip.sig`, and [`release-signers`](https://github.com/Taaanos/oxys/blob/main/docs/release-signers) into the same folder.
2. Print the key fingerprint:

   ```sh
   ssh-keygen -lf release-signers
   ```

3. Confirm that the fingerprint matches:

   ```text
   SHA256:LwCXsIldlnJTEIbwsXmy8q/6twNbhYRjW9FjZ/nLyC0
   ```

   Cross-check this value on [github.com/Taaanos](https://github.com/Taaanos) and [thanosam.com/about](https://www.thanosam.com/about). If the fingerprints do not match, stop and do not open the app.
4. Verify the archive signature:

   ```sh
   ssh-keygen -Y verify -f release-signers -I taaanos-release -n oxys-release -s Oxys.zip.sig < Oxys.zip
   ```

   The output must begin with `Good "taaanos-release" signature`. If it shows anything else, delete the download.

Keep your verified `release-signers` file for future releases. If the file in the repository changes without an announcement, do not trust the new key.

## Other installation methods

- **Download with `curl`:** Files downloaded with `curl` are not quarantined. Verify the signature before extracting:

  ```sh
  curl -LO https://github.com/Taaanos/oxys/releases/latest/download/Oxys.zip
  curl -LO https://github.com/Taaanos/oxys/releases/latest/download/Oxys.zip.sig
  ssh-keygen -Y verify -f release-signers -I taaanos-release -n oxys-release -s Oxys.zip.sig < Oxys.zip
  ditto -x -k Oxys.zip /Applications
  ```

- **Build from source:** Local builds are not quarantined. See [Build from source](../../README.md#build-from-source).

## Update or uninstall

- **Update:** Run `brew upgrade --cask oxys`, or download and verify the latest release from GitHub.
- **Uninstall:** Drag `Oxys.app` to the Trash. Your `.xmp` sidecars remain next to your photos.
