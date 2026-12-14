# ctan-check

Checks whether CTAN mirrors serve the same files as the CTAN master.

```sh
./ctan-check https://ftp.gwdg.de/pub/ctan/   # some mirrors
./ctan-check -a                              # all mirrors
test/run                                     # tests against local mirrors
```

Needs bash, curl (7.84 or newer), rsync, gpg, gpgv, jq and GNU coreutils.
The tests also need Python 3.

## How it works

1. Pick random files from the CTAN index and fetch them once from the master.
2. Download the same files from each mirror over HTTP(S) and compare SHA-512.
3. Check the TeX Live digest on each mirror against the TeX Live signing key.
4. Compare the mirror's `timestamp` with the master's. A file that differs is
   `PENDING` if it changed less than 24 hours before the mirror's last sync, or
   after it.
5. Check mirrors with modified files a second time before reporting them.

Differing files are kept in `~/.cache/ctan-check/evidence`.

Each mirror gets one connection and about one small request per second, 11
requests by default. Run `./ctan-check -h` for options and statuses.

## Limits

- It is a sample. Eight files find a mirror with a third of its files modified
  about 96% of the time, but a single modified file almost never. Repeated runs
  cover more.
- Files above the size limit (`-s`, 1 MiB) are not sampled.
- The master is read over plain rsync. Only the TeX Live digest is signed.
- A mirror could serve different files to other clients.
