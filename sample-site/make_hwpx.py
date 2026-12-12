"""Writes the sample site's Hancom Office (HWPX) files.

- www/files/payment-request.hwpx: an outline heading, a table with a merged cell and a footnote.
- www/cmm/fms/FileDown.do: an application form served the way public boards serve attachments,
  at a download URL without an extension. The static server sends it as
  application/octet-stream, so `qaechi-batch crawl` (0.6.0+) has to tell the kind from the bytes.

Minimal HWPX (OWPML) files with the parts qaechi-parser reads. Run again after changing them; the
output is byte-for-byte the same each time (fixed timestamps), so git only sees real changes.

    python3 sample-site/make_hwpx.py
"""

from __future__ import annotations

import zipfile
from pathlib import Path

WWW = Path(__file__).parent / "www"
NS = ('xmlns:hp="http://www.hancom.co.kr/hwpml/2011/paragraph" '
      'xmlns:hs="http://www.hancom.co.kr/hwpml/2011/section" '
      'xmlns:hh="http://www.hancom.co.kr/hwpml/2011/head"')

HEADER = f"""<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<hh:head {NS} version="1.4" secCnt="1"><hh:refList><hh:paraProperties itemCnt="2">
<hh:paraPr id="0"><hh:heading type="NONE" idRef="0" level="0"/></hh:paraPr>
<hh:paraPr id="1"><hh:heading type="OUTLINE" idRef="0" level="0"/></hh:paraPr>
</hh:paraProperties></hh:refList></hh:head>
"""

CONTENT = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<opf:package xmlns:opf="http://www.idpf.org/2007/opf/" version="" unique-identifier="" id="">
<opf:metadata><opf:title>{title}</opf:title><opf:language>ko</opf:language></opf:metadata>
<opf:manifest>
<opf:item id="header" href="Contents/header.xml" media-type="application/xml"/>
<opf:item id="section0" href="Contents/section0.xml" media-type="application/xml"/>
</opf:manifest>
<opf:spine><opf:itemref idref="header" linear="no"/><opf:itemref idref="section0"/></opf:spine>
</opf:package>
"""

CONTAINER = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<ocf:container xmlns:ocf="urn:oasis:names:tc:opendocument:xmlns:container">
<ocf:rootfiles><ocf:rootfile full-path="Contents/content.hpf"
 media-type="application/hwpml-package+xml"/></ocf:rootfiles></ocf:container>
"""


def p(body: str, para: int = 0) -> str:
    return (f'<hp:p paraPrIDRef="{para}" styleIDRef="0">'
            f'<hp:run charPrIDRef="0">{body}</hp:run></hp:p>')


def t(text: str) -> str:
    return f"<hp:t>{text}</hp:t>"


def cell(row: int, col: int, text: str, rows: int = 1) -> str:
    return (f"<hp:tc><hp:subList>{p(t(text))}</hp:subList>"
            f'<hp:cellAddr colAddr="{col}" rowAddr="{row}"/>'
            f'<hp:cellSpan colSpan="1" rowSpan="{rows}"/></hp:tc>')


def table(*rows: str) -> str:
    return "<hp:tbl>" + "".join(f"<hp:tr>{r}</hp:tr>" for r in rows) + "</hp:tbl>"


FOOTNOTE = ('<hp:ctrl><hp:footNote number="1"><hp:subList>'
            + p(t("부가세 별도 금액입니다.")) + "</hp:subList></hp:footNote></hp:ctrl>")

SECTION = (f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<hs:sec {NS}>'
           + p(t("11월 협력사 지급 요청서"), para=1)
           + p(t("재무팀이 12월 1일에 올린 지급 요청입니다.") + FOOTNOTE)
           + p(table(cell(0, 0, "협력사") + cell(0, 1, "항목") + cell(0, 2, "금액"),
                     cell(1, 0, "Studio Ltd.", rows=2) + cell(1, 1, "디자인 작업")
                     + cell(1, 2, "1,200,000"),
                     cell(2, 1, "환불") + cell(2, 2, "(5,000)"),
                     cell(3, 0, "Cloud Inc.") + cell(3, 1, "호스팅 12개월")
                     + cell(3, 2, "30,000")))
           + p(t("합계 1,225,000원을 12월 10일까지 지급합니다."))
           + "</hs:sec>\n")

FORM = (f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<hs:sec {NS}>'
        + p(t("송년회 참가 신청서"), para=1)
        + p(t("총무팀이 12월 8일에 올린 신청서입니다. 12월 12일까지 제출해 주세요."))
        + p(table(cell(0, 0, "항목") + cell(0, 1, "내용"),
                  cell(1, 0, "일시") + cell(1, 1, "12월 19일 18:30"),
                  cell(2, 0, "장소") + cell(2, 1, "본사 7층 라운지"),
                  cell(3, 0, "회비") + cell(3, 1, "30,000원")))
        + "</hs:sec>\n")

FILES = [
    (WWW / "files" / "payment-request.hwpx", "지급 요청서", SECTION, "11월 협력사 지급 요청서",
     (2026, 12, 1, 0, 0, 0)),
    (WWW / "cmm" / "fms" / "FileDown.do", "송년회 참가 신청서", FORM, "송년회 참가 신청서",
     (2026, 12, 8, 0, 0, 0)),
]


def parts(title: str, section: str, preview: str) -> list[tuple[str, str, int]]:
    return [
        ("mimetype", "application/hwp+zip", zipfile.ZIP_STORED),  # first and stored, as Hancom does
        ("version.xml", '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
                        '<hv:HCFVersion xmlns:hv="http://www.hancom.co.kr/hwpml/2011/version" '
                        'major="5" minor="1" micro="1" buildNumber="0"/>\n', zipfile.ZIP_DEFLATED),
        ("Contents/header.xml", HEADER, zipfile.ZIP_DEFLATED),
        ("Contents/section0.xml", section, zipfile.ZIP_DEFLATED),
        ("Contents/content.hpf", CONTENT.format(title=title), zipfile.ZIP_DEFLATED),
        ("META-INF/container.xml", CONTAINER, zipfile.ZIP_DEFLATED),
        ("Preview/PrvText.txt", preview + "\r\n", zipfile.ZIP_DEFLATED),
    ]


def main() -> None:
    for out, title, section, preview, stamp in FILES:
        out.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(out, "w") as zf:
            for name, text, method in parts(title, section, preview):
                info = zipfile.ZipInfo(name, date_time=stamp)
                info.compress_type = method
                zf.writestr(info, text.encode("utf-8"))
        print(f"wrote {out} ({out.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
