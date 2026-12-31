# <img src="assets/icon/icon.png" width="30" height="30" alt=""> Ping Notes

*Ping Is Not Goodnotes.* A notebook app for handwriting, PDFs and Markdown.

**Ping Notes is a fork of [Saber](https://github.com/saber-notes/saber)**, the open-source handwriting
app by [Adil Hanney](https://github.com/adil192) and its contributors. Its pens, and much of what is
under them, are their work: thank you!

> Work in progress: there are no releases yet.

![A notebook: the outline at the left, text, formulas and a graph drawn by hand, a post-it, and a sheet attached at the side](docs/images/notebook.png)

Handwriting, typed notes, formulas and PDFs live on the same page, and paper sticks to paper: post-its
you can lift, sheets that unfold at the side of a page. The notebook builds its own table of contents,
and you decide what comes first in it.

**Every feature on this page is free: no locked tools, and no limit on the number of notebooks.** (The free plan of Goodnotes, for comparison, [stops at
three](https://support.goodnotes.com/hc/en-us/articles/13808767840015).) The code is open, you do not
need an account, and your notebooks are plain folders on your device.

**Contents:** [Pen](#write-and-draw-with-the-pen) · [Markdown](#type-in-markdown) ·
[PDFs](#pdfs-that-stay-sharp) · [Outline](#an-outline-in-the-order-you-choose) ·
[Pages](#add-move-and-remove-pages) · [Side sheets](#sheets-at-the-side) ·
[Post-its](#post-its-that-behave-like-paper) · [Search](#search-everything) · [Roadmap](#roadmap)

## Write and draw with the pen

![A block on an inclined plane, drawn by hand, with one arrow and its name picked by the lasso](docs/images/drawing.png)

- **Fountain pen, ballpoint, pencil and highlighter**, each with its own color and size.
- **Shapes that straighten themselves:** sketch a line, rectangle, circle, triangle or star and it
  becomes a clean one. Or pick the shape and drag.
- **Lasso:** circle strokes, pictures or text blocks, then move, resize, recolor, copy or duplicate
  them. Drop them on another page, a side sheet or a post-it.
- **Write on anything:** blank pages, PDFs, typed text, side sheets, post-its.
- **Undo** covers everything you do in the notebook, pages and post-its included.

## Type in Markdown

![A page of notes; the block being edited shows its Markdown source, the others are formatted](docs/images/markdown.png)

Only the block you are editing shows its source; everything else is already formatted.

- Titles, lists, checkboxes you can tick, tables, quotes, and code with a copy button.
- **LaTeX formulas**, in a line `$…$` or on their own `$$…$$`.
- **Colored blocks** for theorems, definitions, exercises, examples, proofs, notes and warnings.
- **Click** to write inside the margins, at the height you clicked. **Double-click** to put a free block
  anywhere, even on a PDF next to an exercise.
- Every page keeps its own text, so what you type never pushes your drawings out of place.

## PDFs that stay sharp

| The page | The same page at 1000% |
|---|---|
| ![A page of lecture notes with highlighted words and notes written by hand](docs/images/pdf.png) | ![One highlighted word filling the screen, with sharp edges](docs/images/pdf-zoom.png) |

A PDF is never turned into a picture: it is drawn again from the original file at every zoom.

- **Select and copy** its text; **highlight, underline or strike** it in the colors you like.
- A highlighter that can **snap to the lines** of the text while you draw freehand.
- **Links work**, both to other pages and to the web.
- Write on it, type on it, and add blank pages between its pages for your own notes.

## An outline in the order you choose

The sidebar gathers three things into one tree:

- **Bookmarks**, your own chapters: put them anywhere and nest them as deep as you like;
- **the PDF's own table of contents**, read by itself;
- **the `#` titles** of your Markdown, found while you type.

**You decide who is in charge.** Drag the symbols at the top to change the order, and the whole tree
rearranges; click one to hide or show its entries. This is the same notebook, twice:

| Bookmarks, then PDF, then `#` | PDF, then `#`, then bookmarks |
|---|---|
| ![The tree with the user's bookmarks as chapters; PDF sections and titles are inside them](docs/images/outline-bookmarks.png) | ![The same tree with the PDF sections and titles outside, and the bookmarks inside them](docs/images/outline-pdf.png) |
| Your chapters hold everything else. | The lecture notes lead, your bookmarks follow. |

## Add, move and remove pages

![Page thumbnails at the left, with the menu of a page open](docs/images/pages.png)

- **Thumbnails** of the real pages, as large or small as you like, with their post-its and side sheets.
- **Add** a page before or after any other, also in the middle of a PDF.
- **Drag** to reorder, one page or many at once. **Duplicate** and **delete**; undo brings them back.

## Sheets at the side

![A PDF page with two sheets open at its right, one attached to the other, and two folded ones](docs/images/sheets.png)

When a page is full, attach another one to its side: a worked example, a sketch, a list of new words.

- At the **right or left**, several on each side, and **sheets attached to sheets**.
- **Fold** one and only a strip with its title remains; click the strip to open it again.
- Each has its own size, text and drawings, and never covers the others.

## Post-its that behave like paper

![A page with post-its of several colors, one stuck on another, one see-through over a paragraph](docs/images/postits.png)

- Any **size and color**, on pages, side sheets and **other post-its**; they can stick out of the page.
- The sticky strip can be on **any of the four sides**.
- Type on them, draw on them, drag them somewhere else.
- **See-through** if you want, and only the paper: what you wrote stays solid.

**Click the strip and the post-it lifts.** Label a picture without touching it, lift the names, and test
yourself:

| Post-it down | Post-it lifted |
|---|---|
| ![The parts of a cell, named by hand on a see-through post-it](docs/images/postit-down.png) | ![The same page with the post-it lifted: the cell without names](docs/images/postit-lifted.png) |

## Search everything

![Searching a PDF with a regular expression: every match is highlighted](docs/images/search.png)

- In the open notebook or **across all of them**: PDF text, your Markdown, side sheets and post-its.
- Match case, whole words, or **regular expressions**, like in a code editor.

## Your files stay yours

- A notebook is a **folder**: your PDFs and pictures as they were, and pages in readable JSON.
- It works **offline**, and saves by itself while you work.
- It **imports Saber notes** (`.sbn2`).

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
- [ ] Translations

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

## Thanks to Saber

Ping Notes started in November 2026 from the code of [Saber](https://github.com/saber-notes/saber) and
would not exist without it. Thank you to Adil Hanney and to everyone who contributed to Saber. If you
want a finished app for handwritten notes today, try it, and consider
[supporting its author](https://github.com/sponsors/adil192).

Ping Notes is a separate project, changed in many ways and not endorsed by Saber: please report its
problems [here](https://github.com/paolomongini/ping-notes/issues), not to them.

## License

[GPL-3.0](LICENSE.md), like Saber.
