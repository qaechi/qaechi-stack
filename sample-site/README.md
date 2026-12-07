# Sample site

A small static site for trying `qaechi-batch crawl` without leaving the stack: an intranet-like
home page, two notices (a table with `rowspan`, a Korean page with JSON-LD), a wiki page, a linked
CSV attachment, a linked Hancom Office (HWPX) attachment that `make_hwpx.py` writes, a `noindex`
draft and a `/private/` page that robots.txt disallows.

Start the Scale stack with `--profile sample-site` (and `lake` for the object store). The site is
served on the stack's network only, at `http://sample-site:8080/`. `crawl.yaml` is the crawl spec
`scripts/crawl-smoke.sh` uses.
