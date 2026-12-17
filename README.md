# ctan-check

Checks whether CTAN mirrors serve the same files as the CTAN master.

```sh
./ctan-check -a                        # all mirrors
./ctan-check https://ftp.fau.de/ctan   # some mirrors
prove t                                # tests against local mirrors
```

Needs Perl, curl 7.84+, rsync, gpgv and the modules in `cpanfile`
(`apt install libtext-csv-xs-perl`, `pacman -S perl-text-csv`).
`perldoc ./ctan-check` explains all options and outputs.

## How it works

- Mirrors with rsync hash all files themselves, so nothing is downloaded.
  `-b 5` stops after 5 GB per mirror and goes on in the next run.
- Other mirrors serve random files and archives over HTTP(S), 1000 per run.
  Files that were verified are not asked for again while they stay the same, so
  each run checks new ones. All 70 GB over HTTP(S) would take days per mirror.
- Files updated in the last 24 hours, and older versions, count as outdated.
- A package is a directory with a zip of it beside it. When one of its files is
  new, all of them count as new, as updates bring files with older times.
- Files a mirror lacks over HTTP(S) are asked for again a minute later, and are
  the first to be checked in the next run.
- Each mirror gets its own random sample of files.
- Missing files in `obsolete/` only give a warning. Their content is still checked.
- Files in a directory that the master wrote anew during the check, such as
  `install/`, are not counted as missing.
- Differences in line endings, dates or gzip headers count as minor, broken
  archives as damaged.
- Each server gets one connection at a time and one web request per second.

## Output

- `ctan-check.csv`: one row per file, one column per mirror. Modified files
  that TeX reads or that run code come first, marked `SECURITY`. Only these
  make the run fail.
- `mirrors.csv`: one row per mirror, with the result of the last check.
- `ctan-check.evidence/`: copies of modified files and the master's version.
- `known.csv`: differences that were looked at and are harmless.

Results are reused for 5 days (`-d`) and saved while running.

The latest results of the daily check are at
<https://eagleoutice.github.io/ctan-check/>, with a page per mirror that explains each finding and
links a diff. `site/build` makes the pages. Each run adds a small CSV file of the mirrors and one of
the findings to `history/`.
