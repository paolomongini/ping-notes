# Contributing to Ping Notes

Thank you for helping! Nobody but the maintainer can change this repository directly. Changes are
proposed as pull requests, and the maintainer accepts them, asks for changes, or declines them.

## Bugs and ideas

[Open an issue](https://github.com/paolomongini/ping-notes/issues). For a bug, say what you did, what
you expected, what happened, and on which device. Do not attach private notes.

## Code

1. For anything bigger than a small fix, open an issue first, so that nobody works for nothing.
2. Fork the repository and make a branch from `pin`, the main branch.
3. Make one change per pull request, with a test.
4. Run `./dev.sh check`: formatting, analysis and all tests must pass.
5. Open a pull request towards `pin`. Say what changes and how you tried it, with a picture if it can
   be seen.

To know before you start:

- New code goes in `lib/pin/`. Files from Saber are changed as little as possible.
- Code, comments and commit messages are in English.
- Changes to the file format, saving or import need tests with old and damaged files: a bug there
  loses people's notes.
- You must understand and be able to explain the code you send, however it was written.

Some golden tests need Apple's fonts, once per computer:
`submodules/flutter/bin/dart run golden_screenshot:download_apple_fonts`.

## License

What you contribute is published under the [GPL-3.0](LICENSE.md), like the rest of the project.
