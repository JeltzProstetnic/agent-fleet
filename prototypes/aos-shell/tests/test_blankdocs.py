"""aos/blankdocs.py (CFG-1507 C5, the owner's Q-1507-NAME "a new document asks for its name and folder first"; Q-1507-RETIRE: the
taskbar's Writer and Calc open a new document in the embedded office): the bytes of a NEW, empty office document of each kind,
made here with the standard library — no LibreOffice, no template file, nothing fetched. A package is a zip with the parts the
format requires; every part is well-formed XML; an ODF package has its `mimetype` first and uncompressed, as the standard says.
Whether Collabora Online opens each kind is the Z8 smoke test's proof (S2), not this file's."""
import io
import xml.etree.ElementTree as ET
import zipfile

import pytest

from aos import blankdocs

ALL = ("docx", "xlsx", "pptx", "odt", "ods", "odp", "odg")


def _zip(data):
    return zipfile.ZipFile(io.BytesIO(data))


@pytest.mark.parametrize("ext", ALL)
def test_every_kind_is_a_zip_whose_parts_are_well_formed_xml(ext):
    data = blankdocs.blank(ext)
    assert isinstance(data, bytes) and len(data) > 200
    z = _zip(data)
    assert z.testzip() is None
    for name in z.namelist():
        if name == "mimetype":
            continue
        assert name.endswith((".xml", ".rels")), name
        ET.fromstring(z.read(name))   # well-formed, or ParseError


def test_the_office_open_xml_packages_carry_the_parts_the_format_requires():
    docx = _zip(blankdocs.blank("docx"))
    assert {"[Content_Types].xml", "_rels/.rels", "word/document.xml"} <= set(docx.namelist())
    assert b"wordprocessingml.document.main+xml" in docx.read("[Content_Types].xml")
    assert b"<w:body>" in docx.read("word/document.xml")
    xlsx = _zip(blankdocs.blank("xlsx"))
    assert {"[Content_Types].xml", "_rels/.rels", "xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/worksheets/sheet1.xml"} <= set(xlsx.namelist())
    assert b"<sheet " in xlsx.read("xl/workbook.xml") and b"<sheetData/>" in xlsx.read("xl/worksheets/sheet1.xml")
    pptx = _zip(blankdocs.blank("pptx"))
    assert {"ppt/presentation.xml", "ppt/_rels/presentation.xml.rels", "ppt/slideMasters/slideMaster1.xml", "ppt/slideMasters/_rels/slideMaster1.xml.rels",
            "ppt/slideLayouts/slideLayout1.xml", "ppt/slideLayouts/_rels/slideLayout1.xml.rels", "ppt/slides/slide1.xml",
            "ppt/slides/_rels/slide1.xml.rels", "ppt/theme/theme1.xml"} <= set(pptx.namelist())
    ct = pptx.read("[Content_Types].xml").decode()
    for part in ("/ppt/presentation.xml", "/ppt/slideMasters/slideMaster1.xml", "/ppt/slideLayouts/slideLayout1.xml", "/ppt/slides/slide1.xml", "/ppt/theme/theme1.xml"):
        assert f'PartName="{part}"' in ct, part
    theme = ET.fromstring(pptx.read("ppt/theme/theme1.xml"))
    A = "{http://schemas.openxmlformats.org/drawingml/2006/main}"
    el = theme.find(f"{A}themeElements")
    assert el is not None and all(el.find(A + k) is not None for k in ("clrScheme", "fontScheme", "fmtScheme")), "a theme PowerPoint accepts"
    for rels in ("_rels/.rels", "ppt/_rels/presentation.xml.rels", "ppt/slideMasters/_rels/slideMaster1.xml.rels"):
        assert b"<Relationship " in pptx.read(rels), rels


@pytest.mark.parametrize("ext,mime,body", [("odt", "application/vnd.oasis.opendocument.text", "office:text"),
                                           ("ods", "application/vnd.oasis.opendocument.spreadsheet", "office:spreadsheet"),
                                           ("odp", "application/vnd.oasis.opendocument.presentation", "office:presentation"),
                                           ("odg", "application/vnd.oasis.opendocument.graphics", "office:drawing")])
def test_an_odf_package_has_its_mimetype_first_and_stored_and_the_body_of_its_kind(ext, mime, body):
    z = _zip(blankdocs.blank(ext))
    first = z.infolist()[0]
    assert first.filename == "mimetype" and first.compress_type == zipfile.ZIP_STORED
    assert z.read("mimetype") == mime.encode()
    assert {"META-INF/manifest.xml", "content.xml"} <= set(z.namelist())
    assert mime.encode() in z.read("META-INF/manifest.xml")
    assert f"<{body}".encode() in z.read("content.xml")


def test_the_default_extension_per_app_and_the_name_with_its_extension():
    assert blankdocs.ext_for("writer") == "docx" and blankdocs.ext_for("calc") == "xlsx"
    assert blankdocs.ext_for("impress") == "pptx" and blankdocs.ext_for("draw") == "odg"
    assert blankdocs.ext_for("start") is None and blankdocs.ext_for("") is None and blankdocs.ext_for(None) is None
    # the name he typed: its own office extension wins, else the app's; folders, control characters and dot names are refused
    assert blankdocs.file_name("Angebot Müller", "writer") == "Angebot Müller.docx"
    assert blankdocs.file_name("Zahlen.ods", "calc") == "Zahlen.ods"
    assert blankdocs.file_name("Plan.ODT", "writer") == "Plan.ODT"
    assert blankdocs.file_name("  notes  ", "writer") == "notes.docx"
    assert blankdocs.file_name("report.pdf", "writer") == "report.pdf.docx"   # not an office extension: the app's is added
    assert blankdocs.file_name("old.doc", "writer") == "old.doc" and blankdocs.blank("doc") is None   # his extension stays; no blank of that kind: the caller refuses
    for bad in ("", "   ", "../x", "a/b", "a\\b", ".hidden", "x\x00y", "x" * 200, None, 5):
        assert blankdocs.file_name(bad, "writer") is None, repr(bad)
    assert blankdocs.file_name("x", "start") is None and blankdocs.file_name("x", None) is None


def test_unknown_kinds_give_nothing():
    assert blankdocs.blank("pdf") is None and blankdocs.blank("") is None and blankdocs.blank(None) is None
    assert blankdocs.blank("DOCX") is not None, "case-insensitive"
