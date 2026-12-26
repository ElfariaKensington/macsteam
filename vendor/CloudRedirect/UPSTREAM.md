# CloudRedirect for macSteam

The macOS runtime and Swift services are maintained here in macSteam. They derive from the MIT-licensed [CloudRedirect project](https://github.com/crghofficial/cloudredirect/tree/00969da863c8d7b2e2821ebc2c6cb231bbe56ef2) and the macOS port at revision 6e6b76d7a83deb93e66c9c4da32313356dbfcbfa. The license is included in LICENSE. The native runtime shares macSteam's Dobby checkout. Its Apache license is included under licenses.

The build reads the two public desktop application registrations from the original upstream provider sources at the pinned revision. The build script verifies both file digests before generating the native header and the Config resource. To build offline, set CLOUDREDIRECT_UPSTREAM_SOURCE to an existing checkout of that upstream revision. The packaged application needs no source repository. Personal access and refresh tokens are separate and remain in the login Keychain.
