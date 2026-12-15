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
- Files updated in the last 24 hours, and older versions, count as outdated.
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

The latest results of the weekly check are at
<https://eagleoutice.github.io/ctan-check/>, with a page per mirror that explains each finding and
links a diff. `site/build` makes the pages. Each run adds a small CSV file of the mirrors and one of
the findings to the `history` branch.
