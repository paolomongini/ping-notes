"""Writes text.pdf, the fixture for test/pin/pdf_text_test.dart.

Page 1 (A4): "Hello Pin world", then "esem-" / "pio finale" (a word hyphenated
at the end of a line); a web link over "Hello" and a link to page 2 over
"world". Page 2: A4 with /Rotate 90 and "Rotated" at the same
spot as "Hello" on page 1. Run: python3 make_text_pdf.py
"""

def stream(text):
    return f"<< /Length {len(text)} >>\nstream\n{text}\nendstream"

page1 = ("BT /F1 12 Tf 72 770 Td (Hello Pin world) Tj ET\n"
         "BT /F1 12 Tf 72 750 Td (esem-) Tj ET\n"
         "BT /F1 12 Tf 72 736 Td (pio finale) Tj ET")
page2 = "BT /F1 12 Tf 72 770 Td (Rotated) Tj ET"

objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] "
    "/Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R "
    "/Annots [8 0 R 9 0 R] >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Rotate 90 "
    "/Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica "
    "/Encoding /WinAnsiEncoding >>",
    stream(page1),
    stream(page2),
    "<< /Type /Annot /Subtype /Link /Rect [72 766 100 782] /Border [0 0 0] "
    "/A << /S /URI /URI (https://example.org/pin) >> >>",
    "<< /Type /Annot /Subtype /Link /Rect [140 766 170 782] /Border [0 0 0] "
    "/Dest [4 0 R /XYZ 0 842 0] >>",
]

out = b"%PDF-1.4\n"
offsets = []
for i, body in enumerate(objects, start=1):
    offsets.append(len(out))
    out += f"{i} 0 obj\n{body}\nendobj\n".encode("latin-1")
xref = len(out)
out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
for offset in offsets:
    out += f"{offset:010d} 00000 n \n".encode()
out += (f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\n"
        f"startxref\n{xref}\n%%EOF\n").encode()

with open(__file__.replace("make_text_pdf.py", "text.pdf"), "wb") as f:
    f.write(out)
