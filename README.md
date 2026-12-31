# <img src="assets/icon/icon.png" width="30" height="30" alt=""> Ping Notes

*Ping Is Not Goodnotes.* A notebook app for handwriting, PDFs and Markdown.

> Work in progress: there are no releases yet, and the interface is in Italian.

## What it does

- Notebooks with pages of any size, scrolled as one document.
- Handwriting with fountain pen, ballpoint, pencil, highlighter and shapes.
- PDFs stay sharp at any zoom; their text can be selected, highlighted and searched.
- Markdown on the page, with formulas, tables, code and callouts.
- Post-its, and sheets attached to the side of a page.
- Bookmarks, outline, page thumbnails and search across notebooks.

## Build

Flutter is pinned as a submodule:

```bash
git clone --recurse-submodules https://github.com/paolomongini/ping-notes.git
cd ping-notes
./dev.sh          # run on Linux
./dev.sh check    # format, analysis and tests
```

[`ipad.yml`](.github/workflows/ipad.yml) builds an unsigned IPA for iPad.

## Based on Saber

Ping Notes is a modified version of [Saber](https://github.com/saber-notes/saber) by Adil Hanney and
its contributors, changed since November 2026. It is an independent project, not made or endorsed by
them: please do not report its problems to Saber.

## License

[GPL-3.0](LICENSE.md), like Saber.
