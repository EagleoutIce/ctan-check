# ctan-check

Checks whether CTAN mirrors serve the same files as the CTAN master.

```sh
./ctan-check https://ftp.fau.de/ctan   # some mirrors
./ctan-check -a                        # all mirrors
./ctan-check -u                        # only update mirrors.csv
prove t                                # tests against local mirrors
```

Needs Perl, curl (7.84 or newer), rsync, gpg, gpgv and the modules in `cpanfile`.
Text::CSV_XS is optional, but much faster.

    apt install libtext-csv-perl libtext-csv-xs-perl   # Debian, Ubuntu
    pacman -S perl-text-csv                            # Arch, Manjaro
    cpanm --installdeps .                              # others

## Output

The files are written next to the script, or where `-o` says. Progress is shown
on the terminal, and results are saved every 10 minutes, after listing, and on Ctrl-C.

- `ctan-check.csv`: one row per file, one column per mirror. Files
  that differ without a recent update come first, with `SECURITY` in the column
  `problem`. Cells
  that differ also have size, time and MD5 on the mirror.
- `mirrors.csv`: one row per mirror, with its addresses, whether CTAN lists it
  (`official`), the protocols, the result of the last check, and
  notices of the server, such as moved paths. Mirrors with modified files come
  first, with `SECURITY` in the column `warning`, then those that are outdated or
  could not be checked completely.
- `ctan-check.evidence/`: copies of files that differ, from mirrors and master.
  Copies of files that are fine by now are removed.

## Known differences

`known.csv` lists differences that were looked at and are harmless, such as old
uploads that differ only in a comment, or Cloudflare hiding e-mail addresses in
web pages. They are counted as `known`, not as modified. Each row has a reason.
An empty `md5` or `mirror` matches any, and `*` in a path matches any characters.
Add a row only after comparing the copies in `ctan-check.evidence`.

## GitHub

The workflow runs the tests on every push. Every Monday, and when started by
hand, it also checks the mirrors and keeps the results in the cache of GitHub
Actions for the next run. A run stops after 5 hours, and the next one goes on.
The run fails only if a mirror serves modified files that are not in
`known.csv`, so GitHub sends an e-mail only then. The summary of the run lists
them, and the files, log and copies can be downloaded.

The CSV files are also the cache. Mirrors checked in the last 5 days (`-d`) are skipped
unless they failed, and files that were verified before are only hashed again if
they change. `-f` hashes everything again. `perldoc ./ctan-check` explains all
options, statuses and CSV cells.

## How it works

1. Update the list of mirrors, `mirrors.csv`, from CTAN. Other mirrors stay
   in the list and can be added by hand.
2. List all files on the master and on each mirror with rsync, and compare size
   and time.
3. Let the servers hash all files themselves and compare the hashes. Nothing is
   downloaded, but the first run makes each server read about 70 GB. `-b 5`
   stops after 5 GB per mirror and goes on in the next run.
4. Some rsync servers refuse this, and most mirrors have no rsync at all. There,
   every run downloads 1000 files (`-n`) that were not verified before, half of
   them archives and installers, as most people download those. If 1% of all
   files were modified, 1000 files find that almost certainly.
5. From mirrors with rsync, also download 20 files (`-w`) over HTTP(S), since this
   is what users get.
6. Excuse files that changed less than 24 hours before the last sync of the
   mirror, or after it. An older version of a file counts as outdated, not as
   modified.

Each mirror gets one connection at a time and at most one web request per second.
