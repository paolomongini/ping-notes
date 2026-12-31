# <img src="assets/icon/icon.png" width="30" height="30" alt=""> Ping Notes

*Ping Is Not Goodnotes.*

Ping Notes is a free notebook app in which you write by hand, type in Markdown and annotate PDFs on the same pages.
It is a fork of [Saber](https://github.com/saber-notes/saber), the open-source handwriting app by [Adil Hanney](https://github.com/adil192) and its contributors, whose pens it still uses.

> The app is under development and has not been released yet. If you want to try it today, you can [build it on Linux](#build).

![A notebook with its outline, typed notes with formulas, a graph drawn by hand, a post-it and a sheet attached at the side](docs/images/notebook.png)

All the features described below are included in the free app, and you can create as many notebooks as you want.
As a comparison, the free plan of Goodnotes [is limited to three notebooks](https://support.goodnotes.com/hc/en-us/articles/13808767840015).
You can use Ping Notes offline and without an account, because the notebooks are stored as folders on your device.

[Handwriting](#handwriting) · [PDFs](#pdfs) · [Markdown](#markdown-and-formulas) · [Outline](#outline) · [Pages](#pages) · [Side sheets](#side-sheets) · [Post-its](#post-its) · [Search](#search) · [Roadmap](#roadmap)

## Handwriting

You can write with a fountain pen, a ballpoint, a pencil or a highlighter, and each of them remembers its own color and size.
If you sketch a line, a rectangle, a circle or a triangle with the shape tool, the app replaces the sketch with a clean shape when you lift the pen.

![A block on an inclined plane, drawn by hand, with an arrow and its name selected by the lasso](docs/images/drawing.png)

With the lasso you circle a part of a drawing, such as the green arrow in this picture, and then you move it, resize it, recolor it or copy it.
A selection can also be dropped on another page or on a post-it.

## PDFs

When you import a PDF, Ping Notes creates a notebook with one page for each page of the document, in the original size.
The table of contents of the PDF appears in the sidebar, its links can be clicked, and the file you started from is not modified.

![A PDF just imported, with its table of contents in the sidebar](docs/images/pdf-import.png)

You can then write anywhere on these pages.
In the next picture the two words in the text were highlighted by selecting them, as in a PDF reader, while the formula, the figure and the handwritten note were highlighted freehand with the pen.
Text can also be underlined, struck through and copied.

![The first page with selected words highlighted, and a formula, a part of the figure and a handwritten note highlighted by hand](docs/images/pdf.png)

Many apps convert the pages of a PDF into images, which become blurry when you zoom in.
Ping Notes keeps the original file and draws the visible part of the page again at each zoom level, so small print and figures remain sharp up to 1000%.

![The word "wavelength" at 1000% zoom, with sharp edges](docs/images/pdf-zoom.png)

## Markdown and formulas

Typed text is written in Markdown and formatted while you type.
The paragraph with the cursor shows its source, like the theorem in this picture, and the rest of the page looks as it will when you read it.

![A page of notes in which the block being edited shows its Markdown source](docs/images/markdown.png)

Besides titles, lists, tables and code, you can insert LaTeX formulas, checkboxes and colored blocks for theorems, definitions, exercises and proofs.
A click starts writing inside the margins of the page, at the height of the click.
With a double click you place a separate text block at that point, for example next to an exercise in a PDF.

## Outline

The outline in the sidebar is a tree that you use to move around the notebook.
It contains the bookmarks that you add as chapters and subchapters, the table of contents of the imported PDFs, and the `#` titles found in your Markdown text.

Since these entries often overlap, you choose which kind comes first by dragging the symbols above the tree.
The two pictures show one notebook with two different orders.

| Bookmarks, PDF, `#` titles | PDF, `#` titles, bookmarks |
|---|---|
| ![The outline with the bookmarks as chapters, and the PDF sections and titles inside them](docs/images/outline-bookmarks.png) | ![The outline with the PDF sections and titles at the top level, and the bookmarks inside them](docs/images/outline-pdf.png) |

On the left the bookmarks "Physics" and "Lecture 3" act as chapters and contain the sections of the PDF.
On the right the sections of the PDF are at the top level, and the bookmark "On the exam" is found inside one of them.
Each kind of entry can also be hidden with a click on its symbol.

## Pages

The sidebar also shows a thumbnail of each page.
From there you add, duplicate, delete and reorder pages, one at a time or several together, and every change can be undone.
In this picture a blank page has been added between two pages of a PDF and used for some examples.

![Page thumbnails, with a handwritten page between two pages of a PDF](docs/images/pages.png)

## Side sheets

If a page is full, you can attach another sheet to its right or left side and continue there.

![A PDF page with two open sheets at its right and two folded ones](docs/images/sheets.png)

A sheet has its own size, text and drawings, and other sheets can be attached to it, like the sketch next to the worked example.
When you do not need a sheet, you fold it with a click and a narrow strip with its title remains next to the page.
"New words" and "Questions" are folded in this picture.

## Post-its

Post-its can be placed on pages, on side sheets and on other post-its, and they can stick out of the page.
You choose their color, their size and the side with the adhesive strip, and you can type or draw on them.

![A page with post-its of different colors, one attached to another and a transparent one over a paragraph](docs/images/postits.png)

A post-it can also be made transparent.
In the example below, the parts of a cell are named on a transparent post-it that covers the picture.
A click on the adhesive strip lifts the post-it and uncovers the cell without the names, which is useful when you want to test yourself before an exam.

| Post-it down | Post-it lifted |
|---|---|
| ![The parts of a cell, named by hand on a transparent post-it](docs/images/postit-down.png) | ![The page with the post-it lifted, and the cell without names](docs/images/postit-lifted.png) |

## Search

You can search in the open notebook or in all your notebooks at once.
The search covers the text of the PDFs and everything you typed, including side sheets and post-its, but handwriting is not recognized.
For more precise searches there are options for upper and lower case, whole words and regular expressions.

![A search with a regular expression, with the results highlighted in a PDF](docs/images/search.png)

## Files

A notebook is a folder that contains your PDFs and images without changes, together with the pages in JSON format.
Changes are saved automatically while you work.
Notes made with Saber (`.sbn2`) can be imported.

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

Ideas, bug reports and code are welcome, and [CONTRIBUTING.md](CONTRIBUTING.md) explains how to send them.

## Thanks to Saber

Ping Notes started in November 2026 from the code of [Saber](https://github.com/saber-notes/saber), and it would not exist without the work of Adil Hanney and of everyone who contributed to that project.
Thank you!
If you need a finished app for handwritten notes today, we recommend Saber, whose author you can [support on GitHub](https://github.com/sponsors/adil192).

Ping Notes is a separate project and is not endorsed by Saber, so please report its problems [here](https://github.com/paolomongini/ping-notes/issues) and not to them.

## License

[GPL-3.0](LICENSE.md), like Saber.
