# Releasing Perch

A notarized disk image opens on any Mac without a trip to System Settings. It needs a paid [Apple Developer Program](https://developer.apple.com/programs/) membership.

## Once per Mac

1. **Make a certificate.** In Keychain Access, choose Certificate Assistant > Request a Certificate From a Certificate Authority, and save the request to disk. At [developer.apple.com](https://developer.apple.com/account/resources/certificates/add), choose **Developer ID Application**, upload the request, then download the certificate and open it. Only the account holder can make one.
2. **Find its name.** It looks like `Developer ID Application: Your Name (TEAMID)`:

   ```bash
   security find-identity -v -p codesigning
   ```

3. **Save the notary login.** Make an app-specific password at [account.apple.com](https://account.apple.com), then run this. It asks for the password and keeps it in the keychain:

   ```bash
   xcrun notarytool store-credentials perch --apple-id <your Apple ID> --team-id <TEAMID>
   ```

Keep a backup of the certificate and its private key. Never commit either, or the password.

## Every release

1. Change `VERSION`: the version, then a build number one higher than the last.
2. Run `./test.sh`.
3. Build, sign, notarize and staple:

   ```bash
   PERCH_SIGN_ID="Developer ID Application: Your Name (TEAMID)" PERCH_NOTARY_PROFILE=perch scripts/make-dmg.sh
   ```

4. Check the result. Every line should say `ok`:

   ```bash
   scripts/check-release.sh dist/Perch-<version>.dmg
   ```

If Apple rejects an upload, `scripts/notarize.sh` prints its log, which names each file and what is wrong with it.
