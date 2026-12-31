# ctan-check

Checks whether CTAN mirrors serve the same files as the CTAN master.

```sh
./ctan-check -a                        # all mirrors
./ctan-check https://ftp.fau.de/ctan   # some mirrors
prove t                                # tests against local mirrors
```

Needs Perl, curl 7.84+, rsync, gpgv, unzip and the modules in `cpanfile`
(`apt install libtext-csv-xs-perl`, `pacman -S perl-text-csv`).

## Options

| Option | Meaning |
|---|---|
| `-a` | update `mirrors.csv` from CTAN and check all mirrors in it |
| `-u` | only update `mirrors.csv` |
| `-o file` | CSV file to write, default `ctan-check.csv` next to the script |
| `-d days` | reuse results younger than this, default 5, 0 checks again |
| `-r hours` | reuse results younger than this of mirrors that were OK, also with `-d 0`, default 0 for none |
| `-f` | hash all files again |
| `-b GB` | hash at most this much per mirror and go on next run, default 0 for all |
| `-n files` | files to download from mirrors that do not hash, small ones first, at most 1 GB, default 1000 |
| `-w files` | files to also download over HTTP(S) from mirrors with rsync, default 20 |
| `-s bytes` | largest file to download, default 50000000 |
| `-g hours` | grace period for recent updates, default 24 |
| `-j jobs` | mirrors checked at the same time, default 12 |
| `-m dir ...` | merge the runs in these directories (each with `ctan-check.csv`, `mirrors.csv` and `ctan-check.evidence`): the newest result of each mirror counts |

A mirror is a URL from `mirrors.csv`, or `web-url[,rsync-url]`; new ones are
added there. Environment: `CTAN_MASTER` (rsync URL), `CTAN_MIRRORS`,
`CTAN_KNOWN`, `CTAN_CACHE` (TeX Live key), `CTAN_AGENT` (User-Agent for HTTP(S), by default one of
those of wget, curl, tlmgr and browsers per mirror), `CTAN_SAVE` (seconds between saves,
600), `CTAN_RATE` (requests per second to a mirror, over two connections together, `10/s`), `CTAN_AGAIN` (seconds before
asking again for missing files and silent servers, 60), `CTAN_TIME` (seconds for the downloads from a mirror, 2700), `CTAN_PART` (`i/n`: with `-a`, check only part i of n,
for several machines; mirrors on one server stay in one part).

Exit status: 0 without modified files, 1 with some, 2 if the check failed or
was stopped.

## How it works

- Mirrors with rsync hash all files themselves, so nothing is downloaded.
  `-b 5` stops after 5 GB per mirror and goes on in the next run.
- Other mirrors serve random files and archives over HTTP(S), 1000 per run.
  Files that were verified are not asked for again while they stay the same, so
  each run checks new ones. Core packages and programs get up to half of the 1 GB per run, so that the many
  small files are not left waiting. All 70 GB over HTTP(S) would take days per mirror. The directory listings
  that most servers show name the files and their sizes, so one request screens a directory: files
  that are not listed or whose size does not fit come first. Only the download decides.
- A server could send changed files only to people, and the true ones to rsync and to checkers. So
  HTTP(S) requests look like those of wget, curl, tlmgr or a browser, and mirrors with rsync also serve
  `-w` files over HTTP(S), half of them programs, installers and archives.
- Core packages (TikZ/PGF, KOMA-Script, the LaTeX base, beamer, biblatex, ...) and programs (latexmk, biber,
  arara, every `.exe`, `.jar`, `.pl`, ...) come first. Mirrors that hash check the core's archives and programs again
  each time, also if they were fine before. From the others up to 200 MB of them are downloaded again.
  Files larger than `-s` are only checked on mirrors that hash.
- A server that does not answer over HTTP(S) is asked again after 1, 5 and 15 minutes, one whose rsync fails after
  1 and 5. Downloads that got no answer are tried once more. The scheduled check then asks mirrors that are still
  DOWN or BLOCKED from another machine.
- The hours behind are from the `timestamp` file of the mirror. A warning tells when at least 20 old files changed
  on the master long before that, as some mirrors copy the timestamp but not all files.
- Files updated in the last 24 hours, and older versions, count as outdated. As anyone can give a changed file an older
  date, only a version that the master had in an earlier run counts as `old`, else the file is `unsure` and gets a
  warning. These versions are remembered in `ctan-check.evidence/versions.csv`, which starts empty: at first, all
  older files are `unsure`.
- A package is a directory with a zip of it beside it. When one of its files is
  new, all of them count as new, as updates bring files with older times.
- Files a mirror lacks over HTTP(S) are asked for again a minute later, and are
  the first to be checked in the next run.
- Each mirror gets its own random sample of files.
- Missing files only give a warning in `obsolete/`, if they are hidden (`.make`), or if they are PHP or object
  files, as many servers skip or refuse these. Their content is still checked.
- Damage by a failing disk or memory is not an attack, but an attack can be made to look like it. So a copy only counts
  as damaged if nothing in it can be someone's code, else as modified:
  - Most differing bytes differ in a single bit, and no run of them differs more.
  - Whole blocks of 4 KiB of a binary file hold zeros or text of other files, but not text at its start.
  - A text file has garbage in it, but no other text.
  - An archive fails its own check, but no member that still unpacks was changed.
  - It is only cut off.
  - Damaged programs need two other damaged files on the mirror that are no programs, as disks do not choose.
  - Other content on each download is no excuse for files that run code or that TeX reads.

  Someone who breaks several files with care can still pass as damage, but the mirror is then DAMAGED and not OK.
  As size and time stay the same, a mirror only gets such files right again with `rsync --checksum`.
- Files in a directory that the master wrote anew during the check, such as
  `install/`, are not counted as missing.
- Differences in line endings, dates or gzip headers count as minor, broken
  archives as damaged. So do headers and footers that a server puts around web
  pages, unless they add scripts.
- Files in which only TeX comments differ are not counted as modified. A
  `%` at the end of a line and docstrip guards such as `%<*package>` still
  count, and files that change `\catcode` or show text verbatim are not judged.
- A web server that runs a PHP file sends its output, not the file: that is
  not counted as a difference, even if the output changes each time.
- Each server gets one rsync connection at a time, or two for HTTP(S), and at most ten web requests per
  second, or one if requests failed in the last run.
- Some servers stop answering after some hundred requests. The check then stops
  too, and counts what it got until then.

## Adding cases

Servers come up with new ways to not send a file as it is. Three tables at the top of `ctan-check` list them, and a new
case takes one line there and a test in `t/mirrors.t`:

- `@BLOCK_PAGES`: what a server sends instead of files, such as a bot check. A mirror that sends many is blocked or
  not fully checked, but not modified. Fewer than 10 are judged like other content, as they could hide a change.
- `@PAGE_EDITS`: what a server adds to every web page, such as a script. Pages that differ only in that are `minor`.

- `@ADS`: ads that a server adds to web pages. Pages that differ only in that are `ads`.

Single files are for `known.csv`.

## Output

Status of a mirror, the worst finding first: MODIFIED (files that TeX reads or
that run code differ), DAMAGED (broken archives or flipped bits), OUTDATED (behind,
or old versions), MISSING (files missing that matter), DIFFERS (documentation or
pictures differ, only TeX comments differ, or pages have ads), INCOMPLETE (stopped, or many requests failed), OK, BLOCKED (answers with a web page such as a
bot check instead of files), DOWN.

Cells of `ctan-check.csv`: `ok` same size and time, `hash` same MD5, `late`
recently updated, `time` only the time differs, `size` other size, `bad` other
content, `old` a version that the master had before, `unsure` an older date, but no version known from the
master, `missing`, `extra`, `link` link on one side only,
`known` looked at and harmless, `minor` only line endings, dates or gzip header,
`damaged` broken archive, `script` the web server runs the file (PHP) and sends
what it prints, `comment` only TeX comments differ, `ads` the server adds only ads to the page, empty for not checked. Differing cells add size, time
and MD5 on the mirror. The column `problem` is `SECURITY` for `size` or `bad` in
a file that TeX reads or that runs code, `check` for other findings.

`known.csv` has the columns `path` (`*` matches anything), `md5`, `mirror` and
`reason`; an empty `md5` or `mirror` matches any.

- `ctan-check.csv`: one row per file, one column per mirror. Modified files
  that TeX reads or that run code come first, marked `SECURITY`. Only these
  make the run fail.
- `mirrors.csv`: one row per mirror, with the result of the last check.
- `ctan-check.evidence/`: copies of modified files and the master's version.
- `known.csv`: differences that were looked at and are harmless.

Results are reused for 5 days (`-d`) and saved while running.

The latest results of the check, which runs every three days, are at
<https://eagleoutice.github.io/ctan-check/>, with a page per mirror that explains each finding and
links a diff. Only security findings (MODIFIED) make that check fail; a part that fails or is
stopped gives a warning. Eight machines check an eighth of the mirrors each (`CTAN_PART`), and `ctan-check -m`
puts their results together. Mirrors that were OK in the last 30 hours are skipped (`-r`). `site/build` makes the pages. Each run adds a small CSV file of the mirrors and one of
the findings to `history/`.
