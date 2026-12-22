#!/usr/bin/env perl
# Build the results page from a small example and check what it shows.
use v5.26;
use warnings;
use Cwd               qw(abs_path);
use File::Basename    qw(dirname);
use File::Path        qw(make_path);
use File::Temp        qw(tempdir);
use IO::Compress::Zip qw(zip $ZipError :zip_method);
use Test::More;

my $root = abs_path(dirname(__FILE__) . '/..');
my $tmp  = tempdir(CLEANUP => 1);
my $bad  = 'https://bad.example/ctan';
my $ok   = 'https://ok.example/ctan';

sub spew {
    my ($file, $text) = @_;
    make_path(dirname("$tmp/$file"));
    open my $fh, '>:raw', "$tmp/$file" or die $!;
    print {$fh} $text;
    close $fh or die $!;
    return;
}

sub slurp {
    open my $fh, '<', "$tmp/$_[0]" or return '';
    local $/;
    return scalar <$fh>;
}

# A changed style file and a zip file with a broken member.
spew('ctan-check.evidence/master/c/a.sty',                 "\\def\\a{1}\n");
spew('ctan-check.evidence/bad.example_ctan/rsync/c/a.sty', "\\def\\a{2}\n");
my $data = 'x' x 5000;
zip \$data => "$tmp/ctan-check.evidence/master/c/b.zip",
    Name   => 'b.txt',
    Method => ZIP_CM_STORE
    or die $ZipError;
my $zip = slurp('ctan-check.evidence/master/c/b.zip');
substr($zip, 100, 4) = 'XXXX';
spew('ctan-check.evidence/bad.example_ctan/rsync/c/b.zip', $zip);

# Single bits that flipped, as on a failing disk.
my $flipped = slurp('ctan-check.evidence/master/c/b.zip');
substr($flipped, 200 + 3 * $_, 1) ^= chr 1 << $_ % 8 for 1 .. 500;
spew('ctan-check.evidence/master/c/d.zip',                 slurp('ctan-check.evidence/master/c/b.zip'));
spew('ctan-check.evidence/bad.example_ctan/rsync/c/d.zip', $flipped);

# A block of another file.
my $blocks = join '', map { chr(($_ * 7) % 251) } 1 .. 14000;
spew('ctan-check.evidence/master/c/f.dll', $blocks);
substr($blocks, 4096, 4096) = substr "other file\n" x 400, 0, 4096;
spew('ctan-check.evidence/bad.example_ctan/rsync/c/f.dll', $blocks);
spew('ctan-check.evidence/bad.example_ctan/rsync/c/h.dll', $blocks);
spew('ctan-check.evidence/master/c/h.dll',                 slurp('ctan-check.evidence/master/c/f.dll'));

spew('ctan-check.csv', <<"END");
path,size,modified,md5,problem,differs,$bad,$ok
c/a.sty,10,2026/01/01 00:00:00,abc,SECURITY,1,bad size=10 time=2026/01/02 00:00:00 md5=def,hash
c/b.zip,99,2026/01/01 00:00:00,abc,check,1,"damaged fails its own check, size=99",hash
c/c.sty,10,2026/01/01 00:00:00,abc,,0,hash,hash
c/d.zip,99,2026/01/01 00:00:00,abc,check,1,"damaged fails its own check, size=99",hash
c/e.txt,10,2026/01/01 00:00:00,abc,check,1,"minor line endings, size=11",hash
c/f.dll,14000,2026/01/01 00:00:00,abc,check,1,"damaged blocks of other files, md5=def",hash
c/h.dll,14000,2026/01/01 00:00:00,abc,SECURITY,1,"bad looks damaged, md5=def",hash
c/g.txt,10,2026/01/01 00:00:00,abc,check,1,"minor only dates, md5=def",hash
c/pkg/doc/x.tex,10,2026/01/01 00:00:00,abc,check,1,missing,hash
c/pkg.zip,10,2026/01/01 00:00:00,abc,,0,hash,hash
END
spew('mirrors.csv', <<"END");
web,rsync,official,protocols,checked,status,warning,verified,web_check,rsync_check,server_hash,hours_behind,listed,hashed,differences,notice
$bad,rsync://bad.example/ctan,yes,https+rsync,2026-01-02T03:04:05Z,MODIFIED,SECURITY: 1 modified files,50.00%,ok,ok,ok,1,3,1,1 bad; 1 damaged,
$ok,,yes,https,2026-01-02T03:04:05Z,OK,,100.00%,ok,,no,0,0,3,,
END

is
    system($^X, "$root/site/build", '-r', map({ "$tmp/$_" } qw(ctan-check.csv mirrors.csv history)),
    "$tmp/site"),
    0,
    'build';
like slurp('site/index.html'), qr/A check is running.*MODIFIED.*bad\.example.*OK.*ok\.example/s,
    'mirror list';
like slurp('site/index.html'), qr/<summary>Status descriptions<\/summary>/, 'status descriptions';
like slurp('site/index.html'), qr/data-only="Official".*<\/table>\n<p><button data-download="mirrors\.csv"/s,
    'filter and download';
my $page = slurp('site/mirror/bad.example_ctan.html');
like $page, qr/SECURITY.*<b>a\.sty<\/b>.*could be an attack.*>other content</s, 'reason of a modified file';
like $page, qr/check.*<span class="same">c\/<\/span><b>b<\/b>\.zip.*>broken: fails its own check</s,
    'reason of a damaged file';
like $page, qr/>only dates</, 'reason of a harmless difference';
like slurp('site/diff/bad.example_ctan_c_f.dll.txt'), qr/One whole block of 4 KiB holds.*--checksum/s,
    'blocks of other files are explained';
unlike slurp('site/diff/bad.example_ctan_c_h.dll.txt'), qr/failing disk/, 'an attack is not called damage';
unlike slurp('site/diff/bad.example_ctan_c_b.zip.txt'), qr/whole block/,  'other changes are no blocks';
like $page,                                             qr/<b>pkg<\/b>\/doc\/x\.tex/, 'package of a file';
like $page, qr/<span class="same">size=10<\/span> time=2026\/01\/01 00:00:00 md5=abc</,
    'what is the same is gray';
like slurp('site/diff/bad.example_ctan_c_a.sty.txt'), qr/^-\\def\\a\{1\}\n\+\\def\\a\{2\}$/m, 'diff of text';
like slurp('site/diff/bad.example_ctan_c_b.zip.txt'), qr/differ in 1 regions.*bad CRC/s, 'diff of a zip file';
like slurp('site/diff/bad.example_ctan_c_d.zip.txt'), qr/differ in a single bit/,
    'flipped bits are explained';
unlike slurp('site/diff/bad.example_ctan_c_b.zip.txt'), qr/single bit/, 'other changes are not called so';
like $page,
    qr{searched at <a href="https://bad\.example/ctan/c/pkg/doc/x\.tex">.*searched at rsync://bad\.example/ctan/c/pkg/doc/x\.tex<br>should be as on rsync://[^<]*/CTAN/c/pkg/doc/x\.tex<},
    'places of a missing file';
like $page,
    qr{Files that differ.*a\.sty</b>.*<details><summary>Harmless differences \(2\)</summary>.*e\.txt</b>}s,
    'harmless differences are folded';
like slurp('site/summary.md'),              qr/Possible attacks.*bad\.example/s, 'summary';
like slurp('history/2026-01-02.csv'),       qr/^mirror,status/,                  'history of mirrors';
like slurp('history/2026-01-02-files.csv'), qr/c\/a\.sty.*\n.*c\/b\.zip/,        'history of findings';
ok -f "$tmp/site/history/index.html", 'list of earlier runs';

# The status since the first run that had it.
my $later = slurp('mirrors.csv') =~ s/2026-01-02T/2026-01-09T/gr =~ s/,OK,/,DOWN,/r;
spew('later.csv', $later);
is system($^X, "$root/site/build", map({ "$tmp/$_" } qw(ctan-check.csv later.csv history)), "$tmp/site"), 0,
    'build a later run';
like slurp('site/index.html'), qr/MODIFIED<\/a><\/td><td>2026-01-02<.*DOWN<\/a><\/td><td>2026-01-09</s,
    'status since';
like slurp('site/mirror/bad.example_ctan.html'), qr/MODIFIED since 2026-01-02, tracked since 2026-01-02/,
    'status since on the mirror page';

done_testing;
