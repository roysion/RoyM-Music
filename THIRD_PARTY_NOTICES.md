# Third-Party Notices

RoyM音乐 itself is released under the MIT License (see [`LICENSE`](LICENSE)).

Starting with v1.2.0, the LX Music compatible JavaScript runtime, the built-in
platform search adapters and part of the cryptography code were implemented
with reference to the following open-source projects:

## LX Music

- Repository: <https://github.com/lyswhut/lx-music-desktop>
- Mobile repository: <https://github.com/lyswhut/lx-music-mobile>
- License: Apache License 2.0
- License copy: [`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt)

The LX custom-source protocol, the mobile host API behavior and the public
platform request formats were used as compatibility references. RoyM音乐 is not
affiliated with or endorsed by LX Music or its authors.

## lx_music-for-dsh

- Repository: <https://github.com/CyberryRe/lx_music-for-dsh>
- License: Apache License 2.0
- License copy: [`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt)

The multi-platform search request formats and response conventions were used
as implementation references. The Swift implementations in this project were
written for RoyM音乐.

## Beans Music

- Repository: <https://github.com/XIaodou0416/Beans-Music>
- License: MIT License
- License copy: [`LICENSES/Beans-Music-MIT.txt`](LICENSES/Beans-Music-MIT.txt)

The big-integer modular exponentiation and raw RSA encryption used by the
NetEase weapi implementation are adapted from Beans Music's NetEase crypto
implementation. The JavaScriptCore runtime design also benefited from studying
Beans Music's LX runner.

## LRCLIB

- Repository: <https://github.com/tranxuanthang/lrclib>
- API documentation: <https://lrclib.net/docs>
- License: MIT License
- License text: <https://github.com/tranxuanthang/lrclib/blob/main/LICENSE>

Starting with v1.4.0, the optional online-lyrics fallback uses the public
LRCLIB API. Lyrics records are supplied by LRCLIB and its contributors. No
LRCLIB code is embedded in RoyM音乐.

## Notes

- No LX Music, lx_music-for-dsh or Beans Music binary frameworks are embedded
  in the application. Their JavaScript source files are not redistributed
  with RoyM音乐.
- Online lyrics are fetched from the public LRCLIB API. No LRCLIB source code
  is embedded in the application.
- LX custom-source scripts imported by the user are stored locally on the
  user's device and are not part of this repository.
- All other frameworks used by the app (SwiftUI, AVFoundation, JavaScriptCore,
  CommonCrypto, Combine, etc.) are Apple system frameworks.
