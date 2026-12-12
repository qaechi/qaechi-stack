# Sample site

A small static site for trying `qaechi-batch crawl` without leaving the stack: an intranet-like
home page, two notices (a table with `rowspan`, a Korean page with JSON-LD), a wiki page, a linked
CSV attachment, a linked Hancom Office (HWPX) attachment that `make_hwpx.py` writes, a `noindex`
draft and a `/private/` page that robots.txt disallows.

A notice board (`/board/list.html`) shows two habits of public sites: its post opens through
`fn_view('...')` (followed with the `links` rule in `crawl.yaml`), and its attachment is served
from `/cmm/fms/FileDown.do?atchFileId=...`, a download URL without an extension (an HWPX file that
`make_hwpx.py` also writes, which the crawler recognises by its content).

Start the Scale stack with `--profile sample-site` (and `lake` for the object store). The site is
served on the stack's network only, at `http://sample-site:8080/`. `crawl.yaml` is the crawl spec
`scripts/crawl-smoke.sh` uses.
