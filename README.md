# <img src="assets/icon/icon.png" width="30" height="30" alt=""> Ping Notes

*Ping Is Not Goodnotes.* A notebook app for handwriting, PDFs and Markdown.

> Work in progress: there are no releases yet, and the interface is in Italian.

![A notebook with text, formulas, drawings, a post-it and a sheet at the side](docs/images/notebook.png)

## What is it?

Ping Notes is a digital notebook for studying and working: pages you write on by hand, type on, and
fill with PDFs and pictures. It is free software, and your notebooks are plain folders on your device.

What makes it different is that paper sticks to paper. A **post-it** can be see-through, so you can
label a picture without touching it. Click its sticky strip and it lifts: the names are gone, and you
can test yourself.

| Post-it down | Post-it lifted |
|---|---|
| ![The parts of a cell, named by hand on a see-through post-it](docs/images/postit-down.png) | ![The same page with the post-it lifted: the cell without names](docs/images/postit-lifted.png) |

## Features

- **Handwriting:** fountain pen, ballpoint, pencil, highlighter, eraser, and a lasso to move, resize,
  recolor and copy.
- **Shapes:** draw a line, arrow, rectangle, circle or triangle, or sketch one by hand and it
  straightens.
- **Text in Markdown:** titles, lists, tables, code, formulas, and colored blocks for theorems,
  definitions and exercises. It is formatted while you write.
- **PDFs:** sharp at any zoom. Select, copy, highlight and underline their text, and follow links.
- **Post-its:** any size, color and transparency, on pages, on sheets and on other post-its.
- **Side sheets:** extra paper attached to the side of a page, folded away until you need it.
- **Outline:** titles, bookmarks and the PDF's own index in one tree, plus page thumbnails.
- **Search:** inside a notebook or across all of them, with whole words and regular expressions.
- **Import** of Saber notes (`.sbn2`).

## Roadmap

In order; it may change.

- [x] Notebooks, PDFs, handwriting, Markdown, search
- [x] Outline, page thumbnails, post-its, side sheets
- [x] Lasso and shapes
- [ ] iPad, with Apple Pencil
- [ ] Vector PDF export
- [ ] Sync with Nextcloud
- [ ] Android
- [ ] Two notebooks side by side, and copying pages between them
- [ ] Inserting pictures, tags and links between notes
- [ ] English and other languages

## Build

Flutter is pinned as a submodule:

```bash
git clone --recurse-submodules https://github.com/paolomongini/ping-notes.git
cd ping-notes
./dev.sh          # run on Linux
./dev.sh check    # format, analysis and tests
```

[`ipad.yml`](.github/workflows/ipad.yml) builds an unsigned IPA for iPad.

## Contribute

Ideas, bug reports and code are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md).

## Based on Saber

Ping Notes is a modified version of [Saber](https://github.com/saber-notes/saber) by Adil Hanney and
its contributors, changed since November 2026. It is an independent project, not made or endorsed by
them: please do not report its problems to Saber.

## License

[GPL-3.0](LICENSE.md), like Saber.
