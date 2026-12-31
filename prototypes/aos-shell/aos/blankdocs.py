"""A new, empty office document's bytes (CFG-1507 C5; the owner's Q-1507-NAME: a new document asks for its name and folder first;
Q-1507-RETIRE: the taskbar's Writer and Calc open a new document in the embedded office, never his desktop LibreOffice).

Made with the standard library alone — no LibreOffice on the Z8, no template file, nothing fetched: each format's smallest valid
package. Office Open XML for Writer, Calc and Impress (docx, xlsx, pptx — what his Office 365 world and the fleet's deliverables
use), OpenDocument for Draw (odg, which has no OOXML counterpart) and for any ODF name he types. Whether Collabora Online opens
each kind is the Z8 smoke test's proof (design §3 S2); tests/test_blankdocs.py checks the packages' shape."""
import io
import re
import zipfile

from . import office

KINDS = {"writer": "docx", "calc": "xlsx", "impress": "pptx", "draw": "odg"}   # the app → the new document's default extension
OFFICE_EXT = ("docx", "xlsx", "pptx", "odt", "ods", "odp", "odg")             # what blank() can make
_NAME = re.compile(r"^[^\x00-\x1f\x7f/\\]{1,120}$")

_RELS_NS = "http://schemas.openxmlformats.org/package/2006/relationships"
_REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
_A = "http://schemas.openxmlformats.org/drawingml/2006/main"
_P = "http://schemas.openxmlformats.org/presentationml/2006/main"
_XML = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'


def ext_for(kind):
    """The default extension of a new document of that app (writer, calc, impress, draw), else None."""
    return KINDS.get(kind) if isinstance(kind, str) else None


def file_name(name, kind):
    """The file name a new document gets from the name he typed: a plain base name (no folder, no control characters, not a
    dot name) with its own office extension, else the app's default added. None when it cannot be a file name."""
    ext = ext_for(kind)
    if not ext or not isinstance(name, str):
        return None
    name = name.strip()
    if not _NAME.match(name) or name.startswith("."):
        return None
    return name if office.is_office(name) else f"{name}.{ext}"   # any office extension he typed is the name's own (blank() may have none for it)


def blank(ext):
    """The bytes of an empty document with that extension (case-insensitive), or None for a kind not made here."""
    ext = ext.lower() if isinstance(ext, str) else ""
    if ext == "docx":
        return _ooxml(_DOCX)
    if ext == "xlsx":
        return _ooxml(_XLSX)
    if ext == "pptx":
        return _ooxml(_PPTX)
    if ext in _ODF:
        return _odf(*_ODF[ext])
    return None


def _ooxml(parts):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        for name, text in parts:
            z.writestr(name, _XML + text)
    return buf.getvalue()


def _rels(*pairs):
    """A .rels part: (id, type suffix, target) triples."""
    body = "".join(f'<Relationship Id="{i}" Type="{_REL}/{t}" Target="{target}"/>' for i, t, target in pairs)
    return f'<Relationships xmlns="{_RELS_NS}">{body}</Relationships>'


def _types(*overrides):
    body = "".join(f'<Override PartName="{p}" ContentType="{c}"/>' for p, c in overrides)
    return ('<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            f'<Default Extension="xml" ContentType="application/xml"/>{body}</Types>')


_DOCX = (
    ("[Content_Types].xml", _types(("/word/document.xml", "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"))),
    ("_rels/.rels", _rels(("rId1", "officeDocument", "word/document.xml"))),
    ("word/document.xml", '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p/>'
                          '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1417" w:right="1417" w:bottom="1134" w:left="1417" '
                          'w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>'),
)

_XLSX = (
    ("[Content_Types].xml", _types(("/xl/workbook.xml", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"),
                                   ("/xl/worksheets/sheet1.xml", "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"))),
    ("_rels/.rels", _rels(("rId1", "officeDocument", "xl/workbook.xml"))),
    ("xl/workbook.xml", f'<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="{_REL}">'
                        '<sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>'),
    ("xl/_rels/workbook.xml.rels", _rels(("rId1", "worksheet", "worksheets/sheet1.xml"))),
    ("xl/worksheets/sheet1.xml", '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData/></worksheet>'),
)

_PML = f'xmlns:a="{_A}" xmlns:r="{_REL}" xmlns:p="{_P}"'
_EMPTY_TREE = ('<p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm>'
               '<a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr></p:spTree>')
_CLR = "".join(f'<a:{k}><a:{"sysClr val=" + chr(34) + v + chr(34) + " lastClr=" + chr(34) + c + chr(34) if k in ("dk1", "lt1") else "srgbClr val=" + chr(34) + c + chr(34)}/></a:{k}>'
               for k, v, c in (("dk1", "windowText", "000000"), ("lt1", "window", "FFFFFF"), ("dk2", "", "44546A"), ("lt2", "", "E7E6E6"),
                               ("accent1", "", "4472C4"), ("accent2", "", "ED7D31"), ("accent3", "", "A5A5A5"), ("accent4", "", "FFC000"),
                               ("accent5", "", "5B9BD5"), ("accent6", "", "70AD47"), ("hlink", "", "0563C1"), ("folHlink", "", "954F72")))
_FONT = '<a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/>'
_FILLS = '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>' * 3
_LINES = '<a:ln w="6350"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>' * 3
_THEME = (f'<a:theme xmlns:a="{_A}" name="AFOS"><a:themeElements><a:clrScheme name="AFOS">{_CLR}</a:clrScheme>'
          f'<a:fontScheme name="AFOS"><a:majorFont>{_FONT}</a:majorFont><a:minorFont>{_FONT}</a:minorFont></a:fontScheme>'
          f'<a:fmtScheme name="AFOS"><a:fillStyleLst>{_FILLS}</a:fillStyleLst><a:lnStyleLst>{_LINES}</a:lnStyleLst>'
          '<a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle>'
          f'<a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst>{_FILLS}</a:bgFillStyleLst></a:fmtScheme>'
          '</a:themeElements></a:theme>')

_PPTX = (
    ("[Content_Types].xml", _types(("/ppt/presentation.xml", "application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"),
                                   ("/ppt/slideMasters/slideMaster1.xml", "application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"),
                                   ("/ppt/slideLayouts/slideLayout1.xml", "application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"),
                                   ("/ppt/slides/slide1.xml", "application/vnd.openxmlformats-officedocument.presentationml.slide+xml"),
                                   ("/ppt/theme/theme1.xml", "application/vnd.openxmlformats-officedocument.theme+xml"))),
    ("_rels/.rels", _rels(("rId1", "officeDocument", "ppt/presentation.xml"))),
    ("ppt/presentation.xml", f'<p:presentation {_PML}><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>'
                             '<p:sldIdLst><p:sldId id="256" r:id="rId2"/></p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/>'
                             '<p:notesSz cx="6858000" cy="9144000"/></p:presentation>'),
    ("ppt/_rels/presentation.xml.rels", _rels(("rId1", "slideMaster", "slideMasters/slideMaster1.xml"), ("rId2", "slide", "slides/slide1.xml"),
                                              ("rId3", "theme", "theme/theme1.xml"))),
    ("ppt/slideMasters/slideMaster1.xml", f'<p:sldMaster {_PML}><p:cSld><p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg>{_EMPTY_TREE}</p:cSld>'
                                          '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" '
                                          'accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>'
                                          '<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>'
                                          '<p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>'),
    ("ppt/slideMasters/_rels/slideMaster1.xml.rels", _rels(("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"), ("rId2", "theme", "../theme/theme1.xml"))),
    ("ppt/slideLayouts/slideLayout1.xml", f'<p:sldLayout {_PML} type="blank" preserve="1"><p:cSld name="Blank">{_EMPTY_TREE}</p:cSld>'
                                          '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>'),
    ("ppt/slideLayouts/_rels/slideLayout1.xml.rels", _rels(("rId1", "slideMaster", "../slideMasters/slideMaster1.xml"))),
    ("ppt/slides/slide1.xml", f'<p:sld {_PML}><p:cSld>{_EMPTY_TREE}</p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>'),
    ("ppt/slides/_rels/slide1.xml.rels", _rels(("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"))),
    ("ppt/theme/theme1.xml", _THEME),
)

_ODF_NS = ('xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
           'xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" '
           'xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" office:version="1.3"')
_ODF = {   # extension → (mime type, the body element's content)
    "odt": ("application/vnd.oasis.opendocument.text", "<office:text><text:p/></office:text>"),
    "ods": ("application/vnd.oasis.opendocument.spreadsheet", '<office:spreadsheet><table:table table:name="Sheet1"><table:table-column/>'
                                                              "<table:table-row><table:table-cell/></table:table-row></table:table></office:spreadsheet>"),
    "odp": ("application/vnd.oasis.opendocument.presentation", '<office:presentation><draw:page draw:name="page1"/></office:presentation>'),
    "odg": ("application/vnd.oasis.opendocument.graphics", '<office:drawing><draw:page draw:name="page1"/></office:drawing>'),
}


def _odf(mime, body):
    """An ODF package: `mimetype` first and stored (the standard's magic), the manifest, an empty document of that kind."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), mime, compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/manifest.xml", _XML + '<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.3">'
                   f'<manifest:file-entry manifest:full-path="/" manifest:version="1.3" manifest:media-type="{mime}"/>'
                   '<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/></manifest:manifest>',
                   compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("content.xml", _XML + f"<office:document-content {_ODF_NS}><office:body>{body}</office:body></office:document-content>",
                   compress_type=zipfile.ZIP_DEFLATED)
    return buf.getvalue()
