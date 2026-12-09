# Retiring fast_rsa: Fortis or PointyCastle

Analysis of 20261102: where `fast_rsa` is used across solidui, solidpod
and solid_auth, the effort to migrate to `fortis` (0.3.3), and the
recommendation to use `pointycastle` directly instead. Nothing has been
changed yet; this records the findings to act on.

## Where fast_rsa is used

### solidui

Not used. The only mention is a commented-out line at
`lib/src/screens/initial_setup_widgets/res_create_form_submission.dart:97`.

### solidpod

One call site.

- `lib/src/solid/utils/key_helper.dart:180`: `genRandRSAKeyPair()` calls
  `fast_rsa.RSA.generate(2048)` and returns the two PEMs. Its only caller
  is `lib/src/solid/utils/key_manager.dart:165`, which runs once when the
  security key is set up.
- All other RSA work (sharing and notification encrypt/decrypt in
  `shared_key_manager.dart` and `notification_pair_key_manager.dart`)
  already uses encrypter_plus `RSA` with `RSAKeyParser`. That parser reads
  both PKCS#1 and PKCS#8 PEMs, so keys already stored on Pods keep working
  whichever format the new generator emits.
- `pubspec.yaml`: `fast_rsa: ^3.8.6`.

### solid_auth

Three call sites, plus knock-on changes.

- `lib/src/dpop/dpop_key_manager.dart:136`: `RSA.generate(2048)` creates
  the DPoP key at every login.
- `lib/src/dpop/dpop_key_manager.dart:117, 138`:
  `RSA.convertPublicKeyToJWK(pem)` turns the public key into a JWK.
- fast_rsa's `KeyPair` type is part of solid_auth's **public API**:
  `DpopKeyManager.keyPair` and `DpopTokenGenerator.generate(keyPair:)`
  (`dpop_token_generator.dart:33, 151, 169`). Replacing it is a breaking
  change and needs a major version bump.
- `test/dpop_token_generator_test.dart:12` imports `KeyPair` from
  fast_rsa and builds `KeyPair('', pem)`.
- `pubspec.yaml` declares fast_rsa's three web assets (`worker.js`,
  `wasm_exec.js`, `rsa.wasm`) and the README documents them. Both go.
- Signing does NOT use fast_rsa: `dpop_signer_native.dart` uses
  dart_jsonwebtoken and `dpop_signer_web.dart` uses Web Crypto.

### Other repos

- `gurriny/indi` and `gurriny/clinic` list fast_rsa in `pubspec.yaml` and
  `web/index.html`.
- `riodash/lib/screens/enrol_code_page.dart` mentions it only in a
  comment.

## What fortis offers

- `await Fortis.rsa().generateKeyPair()` gives a 2048-bit pair by default.
- `privateKey.toPem(format: RsaPrivateKeyFormat.pkcs1)` and
  `publicKey.toPem(format: RsaPublicKeyFormat.pkcs1)` match fast_rsa's
  PKCS#1 output, so the stored key format is unchanged.
- **No JWK export.** solid_auth would build `{kty, n, e}` itself by
  parsing the PEM with pointycastle (already a dependency) and
  base64url-encoding the modulus and exponent: about 10 lines.
- **Web key generation blocks the UI.** fortis generates in pure Dart. On
  native it runs in an isolate; on web it runs synchronously on the main
  thread, and fortis itself logs a warning that RSA-2048 there "can freeze
  the UI for seconds". fast_rsa ran Go WASM in a web worker, so this is a
  real regression at every web login.
- fortis is a thin layer over pointycastle (its only dependency), at
  version 0.3, first published April 2026.

## Effort

| Package      | Work                                                                      | Size                                  |
|--------------|---------------------------------------------------------------------------|---------------------------------------|
| solidui      | nothing                                                                   | none                                  |
| solidpod     | swap one function, update pubspec                                         | ~10 lines, under 1 hour               |
| solid_auth   | keygen, JWK helper, own `KeyPair` type, test, pubspec, README, major bump | ~60-80 lines, half a day plus testing |
| gurriny apps | remove dependency and web asset entries                                   | trivial                               |

## Recommendation

Use **pointycastle directly**, not fortis. Both solidpod and solid_auth
already depend on `pointycastle: ^4.0.0`, and fortis adds little over it
beyond an isolate on native, which is a single `Isolate.run` call.

- **solidpod:** replace `genRandRSAKeyPair()` with pointycastle's
  `RSAKeyGenerator` (2048 bits, exponent 65537, `FortunaRandom` seeded
  from `Random.secure()`), run in `Isolate.run` off web, and encode PKCS#1
  PEMs. Drop `fast_rsa` from `pubspec.yaml`.
- **solid_auth, native:** the same pointycastle generator in an isolate,
  plus a small JWK helper (`kty: RSA`, `n`, `e`, `alg: RS256`) used by
  both `_generate()` and `restoreFromPem()`.
- **solid_auth, web:** generate the DPoP key with Web Crypto
  `crypto.subtle.generateKey` (RSASSA-PKCS1-v1_5, SHA-256), exported to
  PEM/JWK. `dpop_signer_web.dart` already talks to `crypto.subtle`, so
  this keeps web logins fast.
- **solid_auth API:** replace fast_rsa's `KeyPair` with solid_auth's own
  record or class (`publicKey`, `privateKey` PEM strings), update the
  test, remove the web assets from `pubspec.yaml` and the README, and bump
  the major version.
- Do solidpod first (independent and low risk), then solid_auth as a
  separate release.

## Verification

- `flutter analyze` and `flutter test` in each package.
- Against a test Pod: fresh security-key setup (new key pair written and
  readable), sharing and notifications using an existing stored key, and
  login with DPoP on Linux desktop and web.
- On web, time the login to confirm key generation no longer stalls the
  UI.
