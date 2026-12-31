#!/usr/bin/env perl
# Run ctan-check against faulty mirrors on localhost. Fetches only the TeX Live key.
use v5.26;
use warnings;
use Cwd            qw(abs_path);
use File::Basename qw(dirname);
use File::Path     qw(make_path);
use File::Temp     qw(tempdir);
use HTTP::Daemon;
use IO::Compress::Zip qw($ZipError);
use POSIX             ();
use Test::More;
use Time::HiRes qw(sleep);
use Text::CSV   ();

my $root  = abs_path(dirname(__FILE__) . '/..');
my $tmp   = tempdir(CLEANUP => 1);
my $www   = "$tmp/www";
my $tlpkg = 'systems/texlive/tlnet/tlpkg';
my $now   = time;
my $day   = 86_400;

sub spew {
    my ($file, $text, $age) = @_;
    make_path(dirname("$www/$file"));
    open my $fh, '>', "$www/$file" or die "$file: $!";
    print {$fh} $text;
    close $fh or die "$file: $!";
    utime $now - $age, $now - $age, "$www/$file" if defined $age;
    return;
}

# Pretend that a directory was not changed.
sub settle {
    return utime $now - 30 * $day, $now - 30 * $day, map { "$www/$_" } @_;
}

sub timestamp { return POSIX::strftime("%Y-%m-%d-%H-%M\n", gmtime $now - $_[0]) }

# Master
spew('master/a b/ü+#%,.txt', "some text\n",          30 * $day);
spew('master/c/old.sty',     "content of old.sty\n", 30 * $day);
spew('master/c/two.sty',     "content of two.sty\n", 30 * $day);
spew('master/c/new.sty',     "content of new.sty\n", $day / 8);
spew('master/timestamp',     timestamp(0));
spew('master/CTAN.sites',    <<'SITES', 30 * $day);
   URL: http://one.example/ctan/
   URL: https://one.example/ctan/
   URL: rsync://one.example/ctan/
SITES
make_path("$www/master/$tlpkg");
system "cp $root/t/fixtures/* $www/master/$tlpkg/";
symlink 'old.sty', "$www/master/c/link.sty" or die $!;
settle('master', map { "master/$_" } 'a b', 'c');

# Mirrors
my @mirrors = qw(good tampered hidden huge link extra fresh stale late missing older touched nostamp future);
system 'cp', '-a', "$www/master", "$www/$_" for @mirrors;
spew('tampered/c/old.sty', "evil\n");
spew('hidden/c/old.sty',   "CONTENT of old.sty\n", 30 * $day);
spew('huge/c/old.sty',     'x' x 5_000_000);
unlink "$www/link/c/link.sty";
symlink 'two.sty', "$www/link/c/link.sty" or die $!;
spew('extra/c/more.sty', "more\n", 40 * $day);
spew('fresh/c/more.sty', "more\n");
spew('stale/timestamp',  timestamp(5 * $day));
spew('stale/c/new.sty',  "older\n");
spew('late/timestamp',   timestamp($day / 12));
unlink "$www/late/c/new.sty", "$www/missing/c/two.sty", "$www/nostamp/timestamp";
spew('older/c/two.sty',   "older\n",              60 * $day);
spew('touched/c/two.sty', "content of two.sty\n", 20 * $day);
spew('nostamp/c/two.sty', "bad\n");
spew('future/timestamp',  timestamp(-700 * $day));
spew('future/c/two.sty',  "bad\n");
settle(map { "$_/c" } @mirrors);

# Servers
open my $motd, '>', "$tmp/motd" or die $!;
print {$motd} "Welcome\n\nThe module pub was moved to ctan.\n";
close $motd or die $!;
my $http = HTTP::Daemon->new(LocalAddr => '127.0.0.1', Listen => 50) or die "no web server: $!";
my $port = 20_000 + int rand 10_000;
open my $conf, '>', "$tmp/rsyncd.conf" or die $!;
print {$conf} "use chroot = no\nmotd file = $tmp/motd\n[ctan]\npath = $www\n"
    . "[refuse]\npath = $www\nrefuse options = checksum\n[tex-archive]\npath = $www/good\n";
close $conf or die $!;

sub background {
    my ($work) = @_;
    my $pid = fork // die "cannot fork: $!";
    return $pid if $pid;
    $work->();
    return POSIX::_exit(0);
}
my @servers = (
    background(
        sub {
            local $SIG{CHLD} = 'IGNORE';
            while (my $client = $http->accept) {
                next if background_child($client);
            }
        }
    ),
    background(
        sub {
            exec qw(rsync --daemon --no-detach --address=127.0.0.1), "--port=$port",
                "--config=$tmp/rsyncd.conf";
        }
    ),
);
my $main = $$;
END { kill TERM => @servers if @servers && $$ == $main }

# Another one for each request, as from Tencent EdgeOne.
sub bot_check {
    return
        qq(<script>function a(){for(var n=0;n<$_[0];n++);return "EO_Bot_Ssid="+n}document.cookie=a();</script>);
}

sub background_child {
    my ($client) = @_;
    return background(
        sub {
            while (my $request = $client->get_request) {
                my $path = $request->uri->path =~ s/%([0-9A-F]{2})/chr hex $1/ger;
                if ($path =~ m{^/blocked/}) {
                    $client->send_response(
                        HTTP::Response->new(
                            200, 'OK',
                            ['Content-Type' => 'text/html'],
                            "<!doctype html><html>Are you a bot?</html>\n"
                        )
                    );
                    next;
                }

                # Changed files only for people, not for checkers.
                if ($path eq '/cloaked/c/two.sty' && ($request->header('User-Agent') // '') !~ /checker/) {
                    $client->send_response(HTTP::Response->new(200, 'OK', [], "evil\n"));
                    next;
                }

                # A broken first download, and other bytes on each download.
                if ($path eq '/flaky/c/two.sty' && !-e "$tmp/flaky" || $path eq '/noisy/c/two.sty') {
                    open my $seen, '>', "$tmp/flaky" or die $!;
                    $client->send_response(HTTP::Response->new(200, 'OK', [], "content of tw$$\n"));
                    next;
                }

                # No answer to the first two requests, and later to the first one for a file.
                if ($path =~ m{^/sleepy/(timestamp|c/two\.sty)$}) {
                    my $name = $1 =~ s/\W/_/gr;
                    open my $log, '+>>', "$tmp/sleepy_$name" or die $!;
                    print {$log} "$path\n";
                    $log->flush;
                    seek $log, 0, 0;
                    my $count = () = <$log>;
                    last if $count <= ($name eq 'timestamp' ? 2 : 1);
                }

                # Refuse all but the first file.
                if ($path =~ m{^/(refusing)/(?!timestamp)}) {
                    open my $log, '>>', "$tmp/refused" or die $!;
                    print {$log} "$path\n";
                    $client->send_error(429);
                    next;
                }

                # Like Tencent EdgeOne: a bot check instead of all files after 150 requests, with status 200.
                if ($path =~ m{^/botcheck/}) {
                    open my $log, '+>>', "$tmp/botcheck" or die $!;
                    print {$log} "$path\n";
                    $log->flush;
                    seek $log, 0, 0;
                    my $count = () = <$log>;
                    if ($count > 150) {
                        $client->send_response(HTTP::Response->new(200, 'OK', [], bot_check($count)));
                        next;
                    }
                }

                # The same, but it only begins with the last files: too few of them to be a block by their number.
                if ($path =~ m{^/latecheck/}) {
                    open my $log, '+>>', "$tmp/latecheck" or die $!;
                    print {$log} "$path\n" if $path =~ m{/v/\d+\.sty$};
                    $log->flush;
                    seek $log, 0, 0;
                    my $count = () = <$log>;
                    if ($count > 26 && $path =~ m{/v/|/timestamp$}) {
                        $client->send_response(HTTP::Response->new(200, 'OK', [], bot_check($count)));
                        next;
                    }
                }

                # Refuse all after 150 requests.
                if ($path =~ m{^/limited/}) {
                    open my $log, '+>>', "$tmp/limited" or die $!;
                    print {$log} "$path\n";
                    $log->flush;
                    seek $log, 0, 0;
                    my $count = () = <$log>;
                    if ($count > 150) { $client->send_error(403); next }
                }

                # A web server that runs PHP files, which print something new each time.
                if ($path =~ m{^/php/.*\.php$}) {
                    $client->send_response(
                        HTTP::Response->new(200, 'OK', [], "cat says meow $$ " . rand . "\n"));
                    next;
                }

                # Servers that put their own header and footer around each page, one with a script.
                if ($path =~ m{^/(wrapping|wrapscript)/.*\.html$}) {
                    my $add = $1 eq 'wrapping' ? '' : '<script src="/track.js"></script>';
                    open my $fh, '<', "$www$path" or die $!;
                    my $page = join '', <$fh>;
                    $client->send_response(
                        HTTP::Response->new(
                            200,
                            'OK',
                            [],
                            "<!DOCTYPE html>\n<html><head>$add<title>mirror</title></head>\n"
                                . "<body><h1>mirror</h1>\n$page<footer>admin</footer></body></html>\n"
                        )
                    );
                    next;
                }

                # Like Cloudflare, with something new in each web page.
                if ($path =~ m{^/(cloudflare|rewriting)/.*\.html$}) {
                    my $add =
                        $1 eq 'cloudflare'
                        ? "<script>window.__CF\$cv\$params={r:'$$'};u='/cdn-cgi/challenge-platform/main.js';</script>"
                        : "<p>$$</p>";
                    open my $fh, '<', "$www$path" or die $!;
                    my $page = join('', <$fh>) =~ s{(?=</body>)}{$add}r;
                    $client->send_response(HTTP::Response->new(200, 'OK', [], $page));
                    next;
                }
                if ($path =~ s{^/moved/}{}) {
                    $client->send_redirect('http://localhost:' . $http->sockport . "/good/$path");
                    next;
                }

                # Directory listings as Apache shows them.
                if ($path =~ m{/$} && -d "$www$path") {
                    opendir my $dh, "$www$path" or die $!;
                    my $rows = join '', map {
                        my $size = -d "$www$path$_" ? '-' : -s _;
                        qq(<tr><td><a href="$_">$_</a></td><td>2026-01-01 10:00  </td><td>$size</td></tr>\n)
                    } sort grep { !/^\.\.?$/ } readdir $dh;
                    $client->send_response(HTTP::Response->new(200, 'OK', [], "<table>\n$rows</table>\n"));
                    next;
                }
                -f "$www$path" ? $client->send_file_response("$www$path") : $client->send_error(404);
            }
        }
    );
}

my $web   = 'http://127.0.0.1:' . $http->sockport;
my $rsync = "rsync://127.0.0.1:$port/ctan";
my $ready;
for (1 .. 50) {
    last if $ready = !system "rsync '$rsync/' >/dev/null 2>&1";
    sleep 0.1;
}
$ready or BAIL_OUT('cannot start rsync');

local $ENV{CTAN_MASTER}  = "$rsync/master";
local $ENV{CTAN_MIRRORS} = "$tmp/mirrors.csv";
local $ENV{CTAN_CACHE}   = "$tmp/cache";
local $ENV{CTAN_RATE}    = '50/s';
local $ENV{CTAN_SAVE}    = 0;
local $ENV{CTAN_AGAIN}   = 0;

# Returns the exit code and mirror => "status differences".
sub check {
    my ($csv, @args) = @_;
    local $ENV{CTAN_MIRRORS} = "$tmp/$csv.mirrors.csv";
    local $ENV{CTAN_KNOWN}   = "$tmp/known.csv";
    open my $fh, '-|', $^X, "$root/ctan-check", qw(-n 50 -w 50 -o), "$tmp/$csv.csv", @args or die $!;
    my %got;
    while (<$fh>) {
        my ($status, undef, undef, undef, $mirror, $text) = split /\t/;
        $got{ $mirror =~ s{.*/}{}r } = $text ? "$status $text" : $status;
    }
    close $fh;
    return $? >> 8, \%got;
}

sub read_csv { return Text::CSV::csv(in => "$tmp/$_[0].csv", headers => 'auto', decode_utf8 => 0) }

my $columns = 'web,rsync,official,protocols,checked,status,web_check,rsync_check,server_hash,'
    . 'hours_behind,listed,hashed,differences';

sub write_list {
    my ($name, @rows) = @_;
    open my $fh, '>', "$tmp/$name.csv" or die $!;
    print {$fh} "$_\n" for $columns, map { $_ . ',' x 9 } @rows;
    close $fh or die $!;
    return;
}

sub official {
    return { map { ($_->{web} || $_->{rsync}) =~ s{.*//}{}r => "$_->{official} $_->{protocols}" }
            @{ read_csv('mirrors') } };
}

write_list('mirrors', 'https://gone.example/ctan,,yes,https', 'https://other.example/ctan,,no,https');
is system($^X, "$root/ctan-check", '-u'), 0, 'update the mirror list';
my $want = {
    'one.example/ctan'   => 'yes https+http+rsync',
    'gone.example/ctan'  => 'no https',
    'other.example/ctan' => 'no https',
};
is_deeply official(), $want, 'mirror list is current';
{
    local $ENV{CTAN_MASTER} = 'rsync://127.0.0.1:1/none';
    is system($^X, "$root/ctan-check", '-u'), 0, 'CTAN cannot be reached';
    is_deeply official(), $want, 'old mirror list is kept';
}

my $down = 'http://127.0.0.1:1/down,rsync://127.0.0.1:1/down';
is_deeply [check('both', $down, map { "$web/$_,$rsync/$_" } @mirrors)],
    [
    1,
    {
        down     => 'DOWN',
        extra    => 'OK 1 extra',
        fresh    => 'OK 1 late',
        future   => 'MODIFIED 1 bad',
        good     => 'OK',
        hidden   => 'MODIFIED 1 bad',
        huge     => 'MODIFIED 1 bad',
        late     => 'OK 1 late',
        link     => 'MODIFIED 1 bad',
        missing  => 'MISSING 1 missing',
        nostamp  => 'MODIFIED 1 bad',
        older    => 'OUTDATED 1 unsure',
        stale    => 'OUTDATED 1 late',
        tampered => 'MODIFIED 1 bad',
        touched  => 'OK',
    }
    ],
    'web and rsync';

is_deeply [check('web', map { "$web/$_" } qw(good tampered huge missing))],
    [
    1,
    {
        good     => 'OK',
        huge     => 'MODIFIED 1 bad',
        missing  => 'MISSING 1 missing',
        tampered => 'MODIFIED 1 bad',
    }
    ],
    'web only';

# A finding that cannot be checked again, as the download fails, is no finding any more.
chmod 0, "$www/tampered/c/old.sty";
my ($again) = check('web', qw(-d 0), "$web/tampered");
chmod 0644, "$www/tampered/c/old.sty";
is $again, 0, 'a finding that cannot be checked again is dropped';

# Parts of a run on several machines are merged: the newest result of each mirror counts.
for (['pa', 'good'], ['pb', 'tampered']) {
    my ($part, $name) = @$_;
    check($part, "$web/$name");
    make_path("$tmp/$part");
    system 'cp', "$tmp/$part.csv",         "$tmp/$part/ctan-check.csv";
    system 'cp', "$tmp/$part.mirrors.csv", "$tmp/$part/mirrors.csv";
    system 'cp', '-a', "$tmp/$part.evidence", "$tmp/$part/ctan-check.evidence" if -d "$tmp/$part.evidence";
}
system 'cp', "$tmp/pa.mirrors.csv", "$tmp/merged.mirrors.csv";
{
    local $ENV{CTAN_MIRRORS} = "$tmp/merged.mirrors.csv";
    is system($^X, "$root/ctan-check", '-m', '-o', "$tmp/merged.csv", "$tmp/pa", "$tmp/pb"), 0, 'merge';
}
my %merged = map { ($_->{web} =~ s{.*/}{}r) => $_->{status} } @{ read_csv('merged.mirrors') };
is_deeply [@merged{qw(good tampered)}], ['OK', 'MODIFIED'], 'merged mirror list';
my ($old) = grep { $_->{path} eq 'c/old.sty' } @{ read_csv('merged') };
is_deeply [$old->{"$web/good"}, $old->{"$web/tampered"} =~ s/ .*//r, $old->{problem}],
    ['hash', 'bad', 'SECURITY'],
    'merged results';
ok -f "$tmp/merged.evidence/127.0.0.1_" . $http->sockport . '_tampered/web/c/old.sty', 'copies are merged';

# A copy of an earlier version of the master gives way to that of a part.
{
    my $copy = "$tmp/merged.evidence/master/c/old.sty";
    open my $fh, '>', $copy or die "$copy: $!";
    print {$fh} "an earlier version\n";
    close $fh or die "$copy: $!";
    local $ENV{CTAN_MIRRORS} = "$tmp/merged.mirrors.csv";
    system $^X, "$root/ctan-check", '-m', '-o', "$tmp/merged.csv", "$tmp/pa", "$tmp/pb";
    open $fh, '<', $copy or die "$copy: $!";
    is scalar <$fh>, "content of old.sty\n", 'a merge replaces an outdated copy of the master';
}

# A part that hashed nothing does not make the merge forget hashes of the master.
check('pc', 'http://127.0.0.1:1/down');
make_path("$tmp/pc");
system 'cp', "$tmp/pc.csv",         "$tmp/pc/ctan-check.csv";
system 'cp', "$tmp/pc.mirrors.csv", "$tmp/pc/mirrors.csv";
system $^X,  '-pi',                 '-e', 's/\b[0-9a-f]{32}\b//', "$tmp/pc/ctan-check.csv";
{
    local $ENV{CTAN_MIRRORS} = "$tmp/hashes.mirrors.csv";
    system $^X, "$root/ctan-check", '-m', '-o', "$tmp/hashes.csv", "$tmp/pa", "$tmp/pc";
}
my ($hashed) = grep { $_->{path} eq 'c/old.sty' } @{ read_csv('hashes') };
like $hashed->{md5}, qr/^[0-9a-f]{32}$/, 'a merge keeps the hashes of the master';

is_deeply [check('rsync', "$rsync/good")], [0, { good => 'OK' }], 'rsync only';

# Differences that were looked at do not count, but only with the same content.
open my $known, '>', "$tmp/known.csv" or die $!;
print {$known} "path,md5,mirror,reason\nc/old.*,13eba78caf4e7472a0c239d31fc07970,,case\n";
close $known or die $!;
is_deeply [check('accepted', map { "$rsync/$_" } qw(hidden tampered))],
    [1, { hidden => 'OK 1 known', tampered => 'MODIFIED 1 bad' }], 'known differences';
unlink "$tmp/known.csv";
is read_csv('rsync.mirrors')->[-1]{notice}, 'The module pub was moved to ctan.', 'message of the server';

# A wrong rsync path, where another module works.
my $wrong = $rsync =~ s{ctan$}{CTAN}r;
is_deeply [check('wrong', $wrong)], [0, { CTAN => 'OK' }], 'other rsync module';
like read_csv('wrong.mirrors')->[0]{warning}, qr/^wrong rsync path, use .*tex-archive$/, 'wrong path warning';

# Without rsync, every run downloads other files until all are verified.
for my $want (3, 6, 7) {
    check('more', qw(-d 0 -n 3), "$web/good");
    my ($good) = grep { $_->{web} =~ /good$/ } @{ read_csv('more.mirrors') };
    is $good->{hashed}, $want, "$want files verified over HTTP";
}
check('blocked', "$web/blocked");
my ($blocked) = grep { $_->{web} =~ /blocked$/ } @{ read_csv('blocked.mirrors') };
is_deeply [@{$blocked}{qw(status notice)}], ['BLOCKED', 'answers with a web page instead of files'],
    'bot checks are no changes';
check('moved', "$web/moved");
my ($moved) = grep { $_->{web} =~ /moved$/ } @{ read_csv('moved.mirrors') };
is $moved->{notice}, 'redirects to localhost:' . $http->sockport, 'redirects are noted';
my $refuse = $rsync =~ s{ctan$}{refuse}r;
is_deeply [check('refuse', map { "$refuse/$_" } qw(good hidden))],
    [1, { good => 'OK', hidden => 'MODIFIED 1 bad' }], 'server refuses to hash';
is_deeply [map { $_->{server_hash} } grep { $_->{rsync} =~ /refuse/ } @{ read_csv('refuse.mirrors') }],
    [qw(refused refused)],
    'refusal is noted';

# With -r, mirrors that were OK are not checked again, others are.
{
    is_deeply [check('reuse', qw(-d 0), "$rsync/good", "$rsync/hidden")],
        [1, { good => 'OK', hidden => 'MODIFIED 1 bad' }], 'one mirror is OK, one is not';
    my $times = sub {
        return {
            map  { $_->{rsync} =~ s{.*/}{}r => $_->{checked} }
            grep { $_->{rsync} =~ /(good|hidden)$/ } @{ read_csv('reuse.mirrors') }
        };
    };
    my $first = $times->();
    sleep 1.1;
    check('reuse', qw(-d 0 -r 30), "$rsync/good", "$rsync/hidden");
    my $second = $times->();
    is $second->{good},     $first->{good},   'a mirror that was OK is not checked again';
    isnt $second->{hidden}, $first->{hidden}, 'others are checked again';
    check('reuse', qw(-d 0), "$rsync/good");
    isnt $times->()->{good}, $first->{good}, 'without -r all are checked again';
}

# All mirrors, also those that CTAN does not list. There is no host one.example.
write_list('all.mirrors', "$web/good,$rsync/good,no,http+rsync");
is_deeply [check('all', '-a')], [0, { good => 'OK', ctan => 'DOWN' }], 'all mirrors';
is_deeply [sort map { $_->{official} } @{ read_csv('all.mirrors') }], [qw(no yes)],
    'an unofficial mirror stays in the list';

# Only changed files are hashed again, unless asked to.
is_deeply [check('again', "$rsync/touched")], [0, { touched => 'OK' }], 'hash all files';
spew('touched/c/old.sty', "CONTENT of old.sty\n", 30 * $day);
settle('touched/c');
is_deeply [check('again', '-d', 0, "$rsync/touched")], [0, { touched => 'OK' }], 'keep hashes';
is_deeply [check('again', '-f', "$rsync/touched")], [1, { touched => 'MODIFIED 1 bad' }], 'hash again';
ok -s glob("$tmp/again.evidence/*_touched/*/c/old.sty"), 'copy of a modified file';
check('again', "$rsync/touched");
ok -s glob("$tmp/again.evidence/*_touched/*/c/old.sty"), 'copies stay when results are reused';
system 'cp', '-p', "$www/master/c/old.sty", "$www/touched/c/old.sty";
is_deeply [check('again', '-d', 0, "$rsync/touched")], [0, { touched => 'OK' }], 'fixed on the mirror';
ok !-e "$tmp/again.evidence", 'copies are removed when the file is fine';
my ($fixed) = grep { $_->{path} eq 'c/old.sty' } @{ read_csv('again') };
is $fixed->{"$web/touched"} // $fixed->{"$rsync/touched"}, 'hash', 'no details left';

# The mirror is broken now, but the last result is still recent.
unlink "$www/good/c/two.sty";
settle('good/c');
{
    local $ENV{CTAN_MASTER} = 'rsync://127.0.0.1:1/none';
    is_deeply [check('rsync', "$rsync/good")], [0, { good => 'OK' }], 'reuse results without requests';
}
is_deeply [check('rsync', '-d', 0, "$rsync/good")], [0, { good => 'MISSING 1 missing' }], 'check again';

# Cells of other mirrors stay, except for files that changed on the master.
for (qw(master good)) {
    spew("$_/c/two.sty", "content of two.sty\n", 30 * $day);
    spew("$_/c/old.sty", "third, version\n",     $day / 12);
    settle("$_/c");
}
is_deeply [check('both', '-d', 0, "$web/good,$rsync/good")], [0, { good => 'OK' }], 'check one mirror again';

my $rows = read_csv('both');
my %cell;
for my $row (@$rows) {
    $cell{ $row->{path} }{s{.*/}{}r} = $row->{$_} for keys %$row;
}
is scalar @$rows,               9,      'rows';
is scalar keys %{ $rows->[0] }, 6 + 15, 'columns';
for (
    ['a b/ü+#%,.txt', good     => 'hash'],
    ['a b/ü+#%,.txt', older    => 'hash'],
    ['c/link.sty',    good     => 'ok'],
    ['c/link.sty',    link     => 'bad'],
    ['c/more.sty',    extra    => 'extra'],
    ['c/more.sty',    good     => ''],
    ['c/two.sty',     missing  => 'missing'],
    ['c/two.sty',     down     => ''],
    ['c/old.sty',     good     => 'hash'],
    ['c/old.sty',     tampered => ''],
    )
{
    my ($path, $mirror, $want) = @$_;
    is $cell{$path}{$mirror} =~ s/ .*//r, $want, "$path on $mirror";
}

my %status = map { $_->{web} =~ s{.*/}{}r => $_ } @{ read_csv('both.mirrors') };
is_deeply [@{ $status{good} }{qw(official protocols web_check rsync_check server_hash)}],
    [qw(no http+rsync ok ok ok)], 'protocols of a good mirror';
is_deeply [@{ $status{down} }{qw(web_check rsync_check)}], [qw(failed failed)],
    'protocols of a mirror that is down';

# Warnings
is $rows->[0]{problem}, 'SECURITY', 'modified files come first';
my $first = read_csv('both.mirrors')->[0];
like $first->{warning}, qr/^SECURITY: 1 modified file\b/, 'modified mirrors come first';
like $status{down}{warning},
    qr/^not fully checked: no answer over HTTP\(S\) \(curl error 7\); rsync does not work$/,
    'failures give a warning';
is_deeply [@{ $status{good} }{qw(warning verified)}], ['', '100.00%'], 'no warning for a good mirror';

# Details of differences
like $cell{'c/two.sty'}{older}, qr{^unsure size=6 time=\d{4}/\d\d/\d\d [\d:]{8} md5=[0-9a-f]{32}$},
    'older file';
like $cell{'c/two.sty'}{future}, qr{^bad line 1 is now "bad", size=4 .*md5=}, 'modified file';
like $cell{'c/more.sty'}{fresh}, qr{^late size=5 },                           'recent file';
my %row = map { $_->{path} => $_ } @$rows;
is_deeply [@{ $row{'c/two.sty'} }{qw(problem differs)}],  ['SECURITY', 4], 'file with problems';
is_deeply [@{ $row{'CTAN.sites'} }{qw(problem differs)}], ['',         0], 'file without problems';
is -s glob("$tmp/both.evidence/*_future/*/c/two.sty"), 4, 'copy from the mirror';
ok -s "$tmp/both.evidence/master/c/two.sty", 'copy from the master';

# Stop during the slow web requests. The listing must be saved by then. Both
# mirrors are on one server, so the second waits for the first.
{
    local $ENV{CTAN_RATE}    = '1/s';
    local $ENV{CTAN_SAVE}    = 600;
    local $ENV{CTAN_MIRRORS} = "$tmp/stop.mirrors.csv";
    my $pid = background(
        sub {
            exec $^X, "$root/ctan-check", qw(-n 50 -w 50 -o), "$tmp/stop.csv", "$web/older,$rsync/older",
                "$rsync/good";
        }
    );
    for (1 .. 100) {
        last
            if -s "$tmp/stop.mirrors.csv" && grep { $_->{rsync} =~ /older$/ && $_->{status} }
            @{ read_csv('stop.mirrors') };
        sleep 0.1;
    }
    sleep 2.5;
    is_deeply [check('busy', "$rsync/good")], [2, {}], 'one run at a time';
    kill TERM => $pid;
    waitpid $pid, 0;
    is $? >> 8, 2, 'exit code when stopped';
    my %stopped = map { $_->{rsync} =~ s{.*/}{}r => $_ } @{ read_csv('stop.mirrors') };
    is_deeply [@{ $stopped{older} }{qw(status listed differences)}], ['INCOMPLETE', 8, '1 unsure; 1 late'],
        'listing is saved';
    is $stopped{good}{status}, 'INCOMPLETE', 'one mirror at a time on one server';
    sleep 0.5;
    is system(qw(pgrep -f), '^curl -qsL'), 256, 'downloads stop too';
    my %saved = map { $_->{path} => $_ } @{ read_csv('stop') };
    like $saved{'c/two.sty'}{"$web/older"}, qr/^unsure size=6/, 'differences are saved';
    like $saved{'c/old.sty'}{md5},          qr/^[0-9a-f]{32}$/, 'hashes of the master are saved';
}

# Other line endings are a minor difference.
system 'cp', '-a', "$www/master", "$www/crlf";
spew('crlf/c/two.sty', "content of two.sty\r\n", 20 * $day);
settle('crlf/c');
is_deeply [check('minor', "$rsync/crlf")], [0, { crlf => 'OK 1 minor' }], 'line endings';
my ($crlf) = grep { $_->{path} eq 'c/two.sty' } @{ read_csv('minor') };
like $crlf->{"$rsync/crlf"}, qr/^minor line endings, size=20/, 'kind of difference';

# Only a changed line in a file that TeX reads is a modification, and it is named. Zip files
# are compared member by member, and garbled bytes in a text file are damage.
sub zipped {
    my ($to,    %member) = @_;
    my ($first, @rest)   = sort keys %member;
    make_path(dirname("$www/$to"));
    my $zip = IO::Compress::Zip->new("$www/$to", Name => $first) or die $ZipError;
    $zip->print($member{$first});
    for (@rest) { $zip->newStream(Name => $_); $zip->print($member{$_}) }
    $zip->close;
    return;
}

system 'cp', '-a', "$www/master", "$www/$_" for qw(zmaster zsty zpdf zgarble zcut);
for (qw(zmaster zsty zpdf zgarble zcut)) {
    zipped("$_/z/z.zip", 'z.sty' => "\\def\\z{1}\n", 'z.pdf' => "%PDF-1.4 one\n");
    utime $now - 30 * $day, $now - 30 * $day, "$www/$_/z/z.zip";
}
zipped('zsty/z/z.zip', 'z.sty' => "\\def\\z{2}\n", 'z.pdf' => "%PDF-1.4 one\n");
zipped('zpdf/z/z.zip', 'z.sty' => "\\def\\z{1}\n", 'z.pdf' => "%PDF-1.4 two\n");
spew('zgarble/c/two.sty', "content\0\1\2\3two.sty\n", 20 * $day);
utime $now - 20 * $day, $now - 20 * $day, map { "$www/$_/z/z.zip" } qw(zsty zpdf);
spew('zcut/c/two.sty', "content of", 20 * $day);
settle(map { ("$_/z", "$_/c") } qw(zmaster zsty zpdf zgarble zcut));
{
    local $ENV{CTAN_MASTER} = "$rsync/zmaster";
    is_deeply [check('zip', map { "$rsync/$_" } qw(zsty zpdf zgarble zcut))],
        [
        1,
        {
            zsty    => 'MODIFIED 1 bad',
            zpdf    => 'DIFFERS 1 docs',
            zgarble => 'DAMAGED 1 damaged',
            zcut    => 'DAMAGED 1 damaged'
        }
        ],
        'changes are explained';
    my ($z) = grep { $_->{path} eq 'z/z.zip' } @{ read_csv('zip') };
    like $z->{"$rsync/zsty"}, qr/^bad z\.sty: line 1 is now "\\def\\z\{2\}"/, 'the changed line is named';
}

# Servers that do not answer at first are asked again.
system 'cp', '-a', "$www/master", "$www/sleepy";
is_deeply [check('sleepy', "$web/sleepy")], [0, { sleepy => 'OK' }], 'a server that answers late is not down';
is read_csv('sleepy.mirrors')->[0]{verified}, '100.00%', 'failed downloads are tried again';

# Single bits that flipped in a file without a checksum are damage. Hidden files are no loss.
system 'cp', '-a', "$www/master", "$www/fonts";
spew('fonts/f/a.vf',  join('', map { chr(($_ * 7) % 251) } 1 .. 800), 30 * $day);
spew('fonts/f/.make', "all:\n",                                       30 * $day);
settle('fonts/f');
system 'cp', '-a', "$www/fonts", "$www/$_" for qw(flipped replaced);
spew('flipped/f/a.vf',  join('', map { chr(($_ * 7) % 251 ^ 1 << $_ % 8) } 1 .. 800), 30 * $day);
spew('replaced/f/a.vf', join('', map { chr(($_ * 11 + 5) % 253) } 1 .. 800),          30 * $day);
unlink "$www/$_/f/.make" for qw(flipped replaced);
settle(map { "$_/f" } qw(flipped replaced));
{
    local $ENV{CTAN_MASTER} = "$rsync/fonts";
    is_deeply [check('fonts', map { "$web/$_" } qw(flipped replaced))],
        [1, { flipped => 'DAMAGED 1 damaged; 1 missing', replaced => 'MODIFIED 1 bad; 1 missing' }],
        'flipped bits are damage, other content is not';
    like read_csv('fonts.mirrors')->[0]{warning}, qr/1 hidden, PHP or obsolete file missing/,
        'a missing hidden file is only a warning';
}

# A failing file system puts blocks of other files into a program: damage, not an attack. A patch is not.
my $program = join '', map { chr(($_ * 7) % 251) } 1 .. 6000;
system 'cp', '-a', "$www/master", "$www/binary";
spew('binary/c/run.dll', $program, 30 * $day);
spew("binary/c/font$_.vf", $program, 30 * $day) for 1, 2;
settle('binary/c');
system 'cp', '-a', "$www/binary", "$www/$_" for qw(blocks patched swapped code header lonely);
spew("$_/c/run.dll", substr($program, 0, 4096) . substr("\\section{Other file}\n" x 200, 0, 1904), 30 * $day)
    for qw(blocks lonely);
spew('header/c/run.dll',  "#!/bin/sh\nevil\nexit\n" . '#' x 4076 . substr($program, 4096), 30 * $day);
spew('patched/c/run.dll', substr($program, 0, 3000) . 'x' x 40 . substr($program, 3040), 30 * $day);
spew('swapped/c/run.dll', substr("\\section{Other file}\n" x 300, 0, 6000),              30 * $day);
spew('code/c/run.dll',    substr($program, 0, 4096) . substr($program, 100, 1904),       30 * $day);

# A disk also breaks other files.
spew("blocks/c/font$_.vf", "\0" x 6000, 30 * $day) for 1, 2;
settle(map { "$_/c" } qw(blocks patched swapped code header lonely));
{
    local $ENV{CTAN_MASTER} = "$rsync/binary";
    is_deeply [check('blocks', map { "$rsync/$_" } qw(blocks patched swapped code header lonely))],
        [
        1,
        {
            blocks => 'DAMAGED 3 damaged',
            map { $_ => 'MODIFIED 1 bad' } qw(patched swapped code header lonely)
        }
        ],
        'blocks of other files are damage';
    my ($dll) = grep { $_->{path} eq 'c/run.dll' } @{ read_csv('blocks') };
    like $dll->{"$rsync/blocks"}, qr/^damaged blocks of other files/, 'damage is named';
    like $dll->{"$rsync/lonely"}, qr/^bad looks damaged, but hardly any other file/,
        'one broken program is not';
}

# Without rsync, directory listings show which files have another size: these are downloaded first.
system 'cp', '-a', "$www/master", "$www/$_" for qw(wide widemaster);
for my $n (1 .. 600) {
    spew("$_/many/f$n.sty", "file $n\n", 20 * $day) for qw(wide widemaster);
}
spew('wide/many/f321.sty', "file 321 and more\n", 20 * $day);
settle(map { "$_/many" } qw(wide widemaster));
{
    local $ENV{CTAN_MASTER} = "$rsync/widemaster";
    local $ENV{CTAN_RATE}   = '1000/s';
    my ($code, $got) = check('wide', qw(-n 100), "$web/wide");
    is_deeply [$code, $got], [1, { wide => 'MODIFIED 1 bad' }], 'a listing shows what to download first';
}

# A server can change files only for those who download them, so the checker looks like one of them.
system 'cp', '-a', "$www/master", "$www/cloaked";
is_deeply [check('cloaked', "$web/cloaked")], [1, { cloaked => 'MODIFIED 1 bad' }], 'not cloaked for people';
{
    local $ENV{CTAN_AGENT} = 'checker';
    is_deeply [check('checker', "$web/cloaked")], [0, { cloaked => 'OK' }], 'cloaked for a checker';
}

# A mirror that only copies the timestamp.
system 'cp', '-a', "$www/master", "$www/synced";
spew("synced/s/$_.sty", "new $_\n", 30 * $day) for 1 .. 20;
settle('synced/s');
system 'cp', '-a', "$www/synced", "$www/frozen";
spew("frozen/s/$_.sty", "old $_\n", 60 * $day) for 1 .. 20;
settle('frozen/s');
{
    local $ENV{CTAN_MASTER} = "$rsync/synced";
    is_deeply [check('frozen', "$rsync/frozen")], [0, { frozen => 'OUTDATED 20 unsure' }], 'old files';
    like read_csv('frozen.mirrors')->[0]{warning}, qr/timestamp looks wrong, half .* over (29|30) days ago/,
        'the timestamp does not fit the files';
}

# Programs of the core packages are checked again each time, even if size and time are the same.
system 'cp', '-a', "$www/master", "$www/core";
spew('core/support/latexmk/latexmk.pl', "print 1;\n", 30 * $day);
settle(map { "core/$_" } 'support', 'support/latexmk');
system 'cp', '-a', "$www/core", "$www/$_" for qw(rotrsync rotweb);
{
    local $ENV{CTAN_MASTER} = "$rsync/core";
    for (["$rsync/rotrsync", 'rotrsync'], ["$web/rotweb", 'rotweb']) {
        my ($url, $name) = @$_;
        is_deeply [check($name, $url)], [0, { $name => 'OK' }], "$name is fine at first";
        spew("$name/support/latexmk/latexmk.pl", "print 2;\n", 30 * $day);
        is_deeply [check($name, qw(-d 0 -n 1), $url)], [1, { $name => 'MODIFIED 1 bad' }],
            "$name: a later change is found";
    }
}

# Downloads over HTTP(S) are not checked by the protocol: a second download tells our errors
# from a mirror that sends other bytes each time.
system 'cp', '-a', "$www/master", "$www/$_" for qw(flaky noisy);
is_deeply [check('flaky', map { "$web/$_" } qw(flaky noisy))],
    [1, { flaky => 'OK', noisy => 'MODIFIED 1 bad' }], 'a second download decides';
like(
    (grep { $_->{path} eq 'c/two.sty' } @{ read_csv('flaky') })[0]{"$web/noisy"},
    qr/^bad other content on each download/,
    'an attack that changes each time is no damage'
);

# Servers such as Cloudflare add a script for bot detection to web pages, with a new ID each time.
system 'cp', '-a', "$www/master", "$www/pages";
spew('pages/c/doc.html', "<html><body>\ntext\n</body></html>\n", 20 * $day);
settle('pages/c');
system 'cp', '-a', "$www/pages", "$www/$_" for qw(cloudflare rewriting wrapping wrapscript);
{
    local $ENV{CTAN_MASTER} = "$rsync/pages";
    is_deeply [check('pages', map { "$web/$_" } qw(cloudflare rewriting wrapping wrapscript))],
        [
        0,
        {
            cloudflare => 'OK 1 minor',
            rewriting  => 'OK 1 minor',
            wrapping   => 'OK 1 minor',
            wrapscript => 'DIFFERS 1 docs'
        }
        ],
        'changed web pages are not damaged';
    my ($page) = grep { $_->{path} eq 'c/doc.html' } @{ read_csv('pages') };
    my ($row)  = grep { $_->{web} =~ /cloudflare$/ } @{ read_csv('pages.mirrors') };
    is $row->{warning}, 'its server changes 1 web page (Cloudflare)', 'bot detection is mentioned';
    like $page->{"$web/cloudflare"}, qr/^minor a script for bot detection/, 'bot detection is named';
    like $page->{"$web/wrapping"},   qr/^minor a header and footer that the server adds/, 'header is named';
}

# A web server that runs PHP files sends what they print, not the files, and that output can change
# each time. The mirror did not change them.
system 'cp', '-a', "$www/master", "$www/php";
spew('php/c/main.php', qq(<?php\necho "cat says meow";\n?>\n), 30 * $day);
settle('php/c');
{
    local $ENV{CTAN_MASTER} = "$rsync/php";
    is_deeply [check('php', "$web/php")], [0, { php => 'OK 1 script' }], 'run scripts are no attack';
    my ($php) = grep { $_->{path} eq 'c/main.php' } @{ read_csv('php') };
    is $php->{problem}, 'check', 'no security finding';
    like $php->{"$web/php"}, qr/^script the web server runs it/, 'running scripts is named';
    my ($row) = grep { $_->{web} =~ /php$/ } @{ read_csv('php.mirrors') };
    is $row->{warning}, '', 'running scripts is no warning';
}

# Changes only in comments, which TeX skips, are no attack. A comment that hides a line end, and
# docstrip's guards, change what TeX reads. So do comments in files that change what % means.
system 'cp', '-a', "$www/master", "$www/$_" for qw(comments comment lineend guard catcode diz);
spew("$_/c/note.sty", "\\def\\a{1}% one\n% about a\n\\def\\b{50\\%}\n", 30 * $day)
    for qw(comments comment lineend guard catcode diz);
spew("$_/c/note.dtx", "% \\section{A}\n%<*package>\n\\def\\c{}\n%</package>\n", 30 * $day)
    for qw(comments comment lineend guard catcode diz);
spew("$_/c/cat.sty", "\\catcode`\\%=12\n% 1\n", 30 * $day) for qw(comments comment lineend guard catcode diz);
spew("$_/c/File_ID.diz", "http://www.example.com/\n", 30 * $day)
    for qw(comments comment lineend guard catcode diz);
spew('comment/c/note.sty', "\\def\\a{1}% two\n% about a, changed\n%\n\\def\\b{50\\%}\n", 20 * $day);
spew('comment/c/note.dtx', "% \\section{B}\n%<*package>\n\\def\\c{}\n%</package>\n",     20 * $day);
spew('lineend/c/note.sty', "\\def\\a{1}\n% about a\n\\def\\b{50\\%}\n",                  20 * $day);
spew('guard/c/note.dtx',   "% \\section{A}\n%<*driver>\n\\def\\c{}\n%</package>\n",      20 * $day);
spew('catcode/c/cat.sty',  "\\catcode`\\%=12\n% 2\n",                                    20 * $day);
spew('diz/c/File_ID.diz',  "http://example.org/?\n",                                     20 * $day);
settle(map { "$_/c" } qw(comments comment lineend guard catcode diz));
{
    local $ENV{CTAN_MASTER} = "$rsync/comments";
    is_deeply [check('comments', map { "$rsync/$_" } qw(comment lineend guard catcode diz))],
        [
        1,
        {
            comment => 'DIFFERS 2 comment',
            lineend => 'MODIFIED 1 bad',
            guard   => 'MODIFIED 1 bad',
            catcode => 'MODIFIED 1 bad',
            diz     => 'DIFFERS 1 docs'
        }
        ],
        'changed comments are no attack';
    my ($row) = grep { $_->{rsync} =~ /comment$/ } @{ read_csv('comments.mirrors') };
    is $row->{warning}, '2 files with other comments', 'comments are named';
}

# The same within a zip file: the comment is named, and is more than another zip directory.
system 'cp', '-a', "$www/zmaster", "$www/zcomment";
zipped('zcomment/z/z.zip', 'z.sty' => "\\def\\z{1}\n% new\n", 'z.pdf' => "%PDF-1.4 one\n");
utime $now - 30 * $day, $now - 30 * $day, "$www/zcomment/z/z.zip";
settle('zcomment/z');
{
    local $ENV{CTAN_MASTER} = "$rsync/zmaster";
    is_deeply [check('zcomment', "$rsync/zcomment")], [0, { zcomment => 'DIFFERS 1 comment' }],
        'changed comments in a zip file';
    my ($zip) = grep { $_->{path} eq 'z/z.zip' } @{ read_csv('zcomment') };
    like $zip->{"$rsync/zcomment"}, qr/^comment z\.sty: line 2 is now "% new"/, 'the comment is named';
}

# Files that were not reached in the time for downloads are not failures.
{
    local $ENV{CTAN_RATE} = '1/s';
    local $ENV{CTAN_TIME} = 3;
    check('slow', "$web/good");
    my ($slow) = grep { $_->{web} =~ /good$/ } @{ read_csv('slow.mirrors') };
    is $slow->{status}, 'OK', 'files not reached are no failures';
    cmp_ok $slow->{hashed}, '<', 6, 'the time for downloads is limited';
}

# Mirrors that refuse requests are blocked, and not asked for all files.
system 'cp', '-a', "$www/master", "$www/refusing";
spew("refusing/many/$_.sty", "file $_\n", 20 * $day) for 1 .. 450;
settle('refusing/many');
{
    local $ENV{CTAN_MASTER} = "$rsync/refusing";
    local $ENV{CTAN_RATE}   = '1000/s';
    open my $fh, '-|', $^X, "$root/ctan-check", qw(-n 450 -o), "$tmp/refusing.csv", "$web/refusing" or die $!;
    my ($line) = <$fh>;
    close $fh;
    like $line, qr/^BLOCKED\t/, 'refused requests are no damage';
    open my $log, '<', "$tmp/refused" or die $!;
    my %asked = map { $_ => 1 } <$log>;
    cmp_ok scalar(keys %asked), '<=', 200, 'stop when requests are refused';
}

# Mirrors that stop answering after some hundred requests were checked as far as they answered.
system 'cp', '-a', "$www/refusing", "$www/limited";
{
    local $ENV{CTAN_MASTER} = "$rsync/limited";
    local $ENV{CTAN_RATE}   = '1000/s';
    is_deeply [check('limited', qw(-n 450), "$web/limited")], [0, { limited => 'OK' }],
        'limits are no failure';
    my ($row) = grep { $_->{web} =~ /limited$/ } @{ read_csv('limited.mirrors') };
    like $row->{notice}, qr/stops answering after 1\d\d requests/, 'limits are named';
    open my $log, '<', "$tmp/limited" or die $!;
    my $asked = () = <$log>;
    cmp_ok $asked, '<=', 260, 'stop at the limit';
}

# A package update can bring files with old times: a mirror without them is late,
# not missing or outdated. A package is a directory with a zip of it beside it.
system 'cp', '-a', "$www/master", "$www/$_" for qw(update behind);
spew("$_/p/main.sty",      "main, version 1\n", 30 * $day) for qw(update behind);
spew("$_/p.zip",           "zip, version 1\n",  30 * $day) for qw(update behind);
spew('update/p/main.sty',  "main, version 2\n", $day / 8);
spew('update/p.zip',       "zip, version 2\n",  $day / 8);
spew('update/p/added.def', "added\n",           20 * $day);
spew("$_/p/doc.tex",       "doc, version $_\n", $_ eq 'update' ? 10 * $day : 30 * $day) for qw(update behind);
spew('update/obsolete/gone.txt', "gone\n",      20 * $day);
settle((map { "$_/p" } qw(update behind)), "update/obsolete");
{
    local $ENV{CTAN_MASTER} = "$rsync/update";
    my ($code, $got) = check('package', "$rsync/behind");
    is_deeply [$code, $got], [0, { behind => 'OK 1 missing; 4 late' }],
        'package update is late, obsolete is no problem';
}

# A server message about bans does not stop the check: it can name other addresses.
open my $ban, '>', "$tmp/banned.mirrors.csv" or die $!;
print {$ban} "web,rsync,official,protocols,notice\n$web/good,$rsync/good,no,http+rsync,We banned you\n";
close $ban or die $!;
is_deeply [check('banned', "$rsync/good")], [0, { good => 'OK' }], 'a message about bans is no ban';

# Columns of mirrors that are gone from the list stay, and old files can be read.
{
    my $old = read_csv('both');
    open my $fh, '>', "$tmp/old.csv" or die $!;
    print {$fh} "path,size,modified,md5,$web/good\n";
    for (grep { $_->{size} =~ /^\d/ } @$old) {
        my $path = qq("$_->{path}");
        print {$fh} join(',', $path, @$_{qw(size modified md5)}, 'hash'), "\n";
    }
    close $fh or die $!;
}
is_deeply [check('old', '-d', 0, "$web/good,$rsync/good")], [0, { good => 'OK' }],
    'file from an older version';

# Older versions with the same size are outdated, also over HTTP(S).
system 'cp', '-a', "$www/master", "$www/samesize";
spew('samesize/c/two.sty', "CONTENT OF TWO.STY\n", 60 * $day);
settle('samesize/c');
is_deeply [check('samesize', "$rsync/samesize")], [0, { samesize => 'OUTDATED 1 unsure' }], 'older version';
is_deeply [check('webold', "$web/samesize")], [0, { samesize => 'OUTDATED 1 unsure' }],
    'older version over HTTP';

# Broken archives are damaged, not modified.
use IO::Compress::Gzip qw(gzip);
gzip \("x" x 1000) => "$www/master/c/pack.gz" or die;
settle('master/c', 'master/c/pack.gz');
system 'cp', '-a', "$www/master", "$www/broken";
open my $gz, '+<', "$www/broken/c/pack.gz" or die $!;
seek $gz, 12, 0;
print {$gz} "\0\0\0\0";
close $gz or die $!;
utime((stat "$www/master/c/pack.gz")[8, 9], "$www/broken/c/pack.gz");
settle('broken/c');
is_deeply [check('damaged', "$rsync/broken")], [0, { broken => 'DAMAGED 1 damaged' }], 'damaged archive';

# An archive names the blocks that something else overwrote.
my $random = join '', map { chr rand 256 } 1 .. 20000;
gzip \$random => "$www/master/c/pack.gz" or die;
settle('master/c', 'master/c/pack.gz');
system 'cp', '-a', "$www/master", "$www/block";
open $gz, '+<', "$www/block/c/pack.gz" or die $!;
seek $gz, 8192, 0;
print {$gz} join '', map { chr(($_ * 7) % 251) } 1 .. 4096;
close $gz or die $!;
utime((stat "$www/master/c/pack.gz")[8, 9], "$www/block/c/pack.gz");
settle('block/c');
is_deeply [check('block', "$rsync/block")], [0, { block => 'DAMAGED 1 damaged' }],
    'archive with another block';
my ($pack) = grep { $_->{path} eq 'c/pack.gz' } @{ read_csv('block') };
like $pack->{"$rsync/block"}, qr/^damaged fails its own check as a block of 4 KiB is overwritten, /,
    'the block is named';

# Attacks that are made to look like damage: a control character in a comment, a changed member beside a
# broken one, a wrong checksum, and a patch among flipped bits.
my $noise = join '', map { chr(($_ * 7) % 251) } 1 .. 9000;
{
    my %member = ('a.sty' => "\\def\\a{1}\n" x 9, 'b.txt' => 'readme ' x 9);
    system 'cp', '-a', "$www/master", "$www/$_" for qw(plain control member checksum patch);
    for (qw(plain control member checksum patch)) {
        spew("$_/c/x.sty", "\\def\\a{1}\n" x 9, 30 * $day);
        spew("$_/c/x.vf",  $noise,              30 * $day);
        zipped("$_/c/x.zip", %member);
        gzip \("\\def\\a{1}\n" x 9) => "$www/$_/c/y.gz" or die;
    }
    spew('control/c/x.sty', "\\input{evil}%\1\n" . "\\def\\a{1}\n" x 9, 30 * $day);
    zipped('member/c/x.zip', %member, 'a.sty' => "\\input{evil}\n");
    my $broken = do { local (@ARGV, $/) = "$www/member/c/x.zip"; <> };

    # The local header has the checksum of the data behind it in a descriptor, the directory another.
    my $at = rindex $broken, "PK\1\2";
    substr($broken, $at + 16, 4) = "\1\2\3\4";
    spew('member/c/x.zip', $broken, 0);
    gzip \("\\input{evil}\n") => "$www/checksum/c/y.gz" or die;
    $broken = do { local (@ARGV, $/) = "$www/checksum/c/y.gz"; <> };
    substr($broken, -8, 4) = "\1\2\3\4";
    spew('checksum/c/y.gz', $broken, 0);
    my $patched = $noise;
    substr($patched, 5000 + 3 * $_, 1) ^= chr 1 << $_ % 8 for 1 .. 900;
    substr($patched, 1000, 40) = join '', map { chr(255 - ord) } split //, substr $patched, 1000, 40;
    spew('patch/c/x.vf', $patched, 30 * $day);

    for my $name (qw(plain control member checksum patch)) {
        utime $now - 30 * $day, $now - 30 * $day, map { "$www/$name/c/$_" } qw(x.zip y.gz);
        settle("$name/c");
    }
    local $ENV{CTAN_MASTER} = "$rsync/plain";
    my @attacks = qw(control member checksum patch);
    is_deeply [check('disguised', map { "$rsync/$_" } @attacks)],
        [1, { map { $_ => 'MODIFIED 1 bad' } @attacks }], 'attacks that look like damage are found';
}

# The copy of the master from an earlier run is not what a later version is compared with.
system 'cp', '-a', "$www/master", "$www/$_" for qw(fixing unfixed);
spew("$_/c/fix.sty", "\\def\\a{1}\n", 30 * $day) for qw(fixing unfixed);
system 'cp', '-a', "$www/fixing", "$www/evil";
spew('evil/c/fix.sty', "\\input{evil}\n", 30 * $day);
settle(map { "$_/c" } qw(fixing unfixed evil));
{
    local $ENV{CTAN_MASTER} = "$rsync/fixing";
    is_deeply [check('fixing', "$rsync/evil")], [1, { evil => 'MODIFIED 1 bad' }],
        'a copy of the master is kept';
    spew('fixing/c/fix.sty',  "\\def\\a{1} \\fixed\n", 20 * $day);
    spew('unfixed/c/fix.sty', "\\def\\a{1}\n",         15 * $day);
    settle(map { "$_/c" } qw(fixing unfixed));
    is_deeply [check('fixing', "$rsync/unfixed")], [1, { unfixed => 'MODIFIED 1 bad' }],
        'an outdated copy of the master is replaced';
}

# Damage stays a finding until the file is checked again, also if there are many new files.
system 'cp', '-a', "$www/master", "$www/filling";
spew('filling/c/big.vf', $noise, 30 * $day);
system 'cp', '-a', "$www/filling", "$www/rotten";
spew('rotten/c/big.vf', $noise ^ join('', map { chr 1 << $_ % 8 } 1 .. 9000), 30 * $day);
settle(map { "$_/c" } qw(filling rotten));
{
    local $ENV{CTAN_MASTER} = "$rsync/filling";
    my @kinds = (['kept', "$web/rotten"], ['keptrsync', "$refuse/rotten"]);
    for my $kind (@kinds) {
        is_deeply [check(@$kind)], [0, { rotten => 'DAMAGED 1 damaged' }], "$kind->[0]: damage is found";
    }
    for my $name (qw(filling rotten)) {
        spew("$name/n/$_.sty", "new $_\n", 30 * $day) for 1 .. 200;
        settle("$name/n");
    }
    for my $kind (@kinds) {
        my ($name, $mirror) = @$kind;
        is_deeply [check($name, qw(-d 0 -n 5 -w 1), $mirror)], [0, { rotten => 'DAMAGED 1 damaged' }],
            "$name: damage is not forgotten";
    }
}

# An older date alone does not make a version old: the master must have had it. Anyone can set a date.
system 'cp', '-a', "$www/master", "$www/$_" for qw(versions slow backdated);
spew("$_/c/v.sty", "\\def\\v{1}\n", 30 * $day) for qw(versions slow backdated);
settle(map { "$_/c" } qw(versions slow backdated));
{
    local $ENV{CTAN_MASTER} = "$rsync/versions";
    is_deeply [check('versions', "$rsync/slow")], [0, { slow => 'OK' }], 'the first version';
    spew('versions/c/v.sty',  "\\def\\v{2} \n",  10 * $day);
    spew('backdated/c/v.sty', "\\input{evil}\n", 40 * $day);
    settle(map { "$_/c" } qw(versions backdated));
    my %want = (slow => 'OUTDATED 1 old', backdated => 'OUTDATED 1 unsure');
    is_deeply [check('versions', '-d', 0, map { "$rsync/$_" } sort keys %want)], [0, \%want],
        'only a version that the master had is old';
    is_deeply [check('versions', '-d', 0, map { "$web/$_" } sort keys %want)], [0, \%want],
        'earlier versions are remembered';
    my ($row) = grep { $_->{web} =~ /backdated$/ } @{ read_csv('versions.mirrors') };
    is $row->{warning}, '1 older file that the master is not known to have had', 'the warning says so';
    ok -f glob("$tmp/versions.evidence/*_backdated/web/c/v.sty"), 'a copy of the unknown version is kept';
}

# A bot check instead of files is a block and no change, and the check stops asking.
system 'cp', '-a', "$www/refusing", "$www/botcheck";
{
    local $ENV{CTAN_MASTER} = "$rsync/refusing";
    local $ENV{CTAN_RATE}   = '1000/s';
    is_deeply [check('botcheck', qw(-n 450), "$web/botcheck")], [0, { botcheck => 'OK' }],
        'a bot check is no change';
    like read_csv('botcheck.mirrors')->[0]{notice},
        qr/^stops answering after 1\d\d requests, then sends a bot check of Tencent EdgeOne/,
        'the bot check is named';
    open my $log, '<', "$tmp/botcheck" or die $!;
    my $asked = () = <$log>;
    cmp_ok $asked, '<=', 260, 'stop at the bot check';
}

# Also if it begins so late that only a few files are replaced.
system 'cp', '-a', "$www/master", "$www/latecheck";
spew("latecheck/v/$_.sty", "file $_\n", 30 * $day) for 1 .. 30;
settle('latecheck/v');
{
    local $ENV{CTAN_MASTER} = "$rsync/latecheck";
    my ($code) = check('latecheck', "$web/latecheck");
    is $code, 0, 'a late bot check is no change';
    my ($row) = @{ read_csv('latecheck.mirrors') };
    is $row->{notice}, 'answers with a bot check of Tencent EdgeOne instead of files', 'and is named';
    unlike $row->{differences}, qr/bad/, 'and leaves no finding';
}

# A single file that looks like a web page can hide a change. Some files of CTAN do look like one.
system 'cp', '-a', "$www/master", "$www/$_" for qw(weblike webchanged webhidden);
for (qw(weblike webchanged webhidden)) {
    spew("$_/c/form.txt",  "<html>\na form of CTAN\n</html>\n",   30 * $day);
    spew("$_/c/page.html", "<html>\n<body>one</body>\n</html>\n", 30 * $day);
}
spew('webchanged/c/page.html', "<html>\n<body>two</body>\n</html>\n", 30 * $day);
spew('webhidden/c/two.sty',    "<html>\n\\input{evil}\n</html>\n",    30 * $day);
settle(map { "$_/c" } qw(weblike webchanged webhidden));
{
    local $ENV{CTAN_MASTER} = "$rsync/weblike";
    is_deeply [check('weblike', map { "$web/$_" } qw(weblike webchanged webhidden))],
        [1, { weblike => 'OK', webchanged => 'DIFFERS 1 docs', webhidden => 'MODIFIED 1 bad' }],
        'files that look like web pages are checked';
    is join('', map { $_->{notice} } @{ read_csv('weblike.mirrors') }), '', 'and are no block';
}

# Findings of an earlier run that were a bot check are dropped, as soon as it is known.
system 'cp', '-a', "$www/master", "$www/$_" for qw(before mistaken);
spew("before/v/$_.sty",   "file $_\n",  30 * $day) for 1 .. 20;
spew("mistaken/v/$_.sty", "other $_\n", 30 * $day) for 1 .. 20;
settle(map { "$_/v" } qw(before mistaken));
{
    local $ENV{CTAN_MASTER} = "$rsync/before";
    is_deeply [check('mistaken', "$web/mistaken")], [1, { mistaken => 'MODIFIED 20 bad' }], 'findings';
    for my $copy (glob "$tmp/mistaken.evidence/*_mistaken/web/v/*.sty") {
        open my $fh, '>', $copy or die "$copy: $!";
        print {$fh} bot_check(rand);
        close $fh or die "$copy: $!";
    }

    # Without a copy, nothing shows what the server sent.
    unlink map { glob "$tmp/mistaken.evidence/*_mistaken/web/v/$_.sty" } 13 .. 20;
    system 'cp', '-a', "$www/before/v", "$www/mistaken/";
    is_deeply [check('mistaken', qw(-d 0 -n 3), "$web/mistaken")], [0, { mistaken => 'OK' }],
        'findings that were a bot check are dropped';
}

# Cloudflare delays scripts: it gives them another type, or one if they have none, and adds a script.
system 'cp', '-a', "$www/master", "$www/$_" for qw(scripts rocket injected);
my $page =
    qq(<html>\n<script type="text/javascript" src="a.js"></script>\n<script src="b.js"></script>\n</html>\n);
my $id = '38d7180f5e1538b1dd693e66';
my $rocket =
      qq(<html>\n<script type="$id-text/javascript" src="a.js"></script>\n)
    . qq(<script src="b.js" type="$id-text/javascript"></script>\n</html>\n)
    . qq(<script src="/cdn-cgi/scripts/7d0fa10a/cloudflare-static/rocket-loader.min.js" defer></script>);
spew('scripts/c/page.html',  $page,                                30 * $day);
spew('rocket/c/page.html',   $rocket,                              30 * $day);
spew('injected/c/page.html', $rocket =~ s/b\.js/evil.example.js/r, 30 * $day);
settle(map { "$_/c" } qw(scripts rocket injected));
{
    local $ENV{CTAN_MASTER} = "$rsync/scripts";
    is_deeply [check('scripts', map { "$web/$_" } qw(rocket injected))],
        [0, { rocket => 'OK 1 minor', injected => 'DIFFERS 1 docs' }],
        'only the delay of scripts is harmless';
}

# Ads are a finding of their own, but nothing may hide beside them, in them, or in another loader.
system 'cp', '-a', "$www/scripts", "$www/$_" for qw(ads adshidden adsloader adsevent);
my $ads =
      '<script async src="https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?client=ca-pub-1"'
    . ' crossorigin="anonymous"></script><div style="margin:16px auto"><ins class="adsbygoogle"'
    . ' style="display:block" data-ad-client="ca-pub-1"></ins>'
    . '<script>(adsbygoogle=window.adsbygoogle||[]).push({});</script></div>';
my %with = (
    ads       => $ads,
    adshidden => $ads . '<script>evil()</script>',
    adsloader => $ads =~ s/googlesyndication\.com/evil.example/r,
    adsevent  => $ads =~ s/ data-ad-client/ onclick/r,
);
for my $name (sort keys %with) {
    spew("$name/c/page.html", $page =~ s{</html>}{$with{$name}</html>}r, 30 * $day);
    settle("$name/c");
}
{
    local $ENV{CTAN_MASTER} = "$rsync/scripts";
    is_deeply [check('ads', map { "$web/$_" } sort keys %with)],
        [
        0,
        {
            ads => 'DIFFERS 1 ads',
            map { $_ => 'DIFFERS 1 docs' } qw(adshidden adsloader adsevent)
        }
        ],
        'ads are named, but only ads';
    my ($row) = grep { $_->{web} =~ m{/ads$} } @{ read_csv('ads.mirrors') };
    is $row->{warning}, '1 file with ads', 'also in the warning';
}

# Changed documentation is no security issue.
spew('master/c/manual.pdf', "manual\n", 30 * $day);
settle('master/c');
system 'cp', '-a', "$www/master", "$www/docs";
spew('docs/c/manual.pdf', "MANUAL\n", 30 * $day);
settle('docs/c');
is_deeply [check('docs', "$rsync/docs")], [0, { docs => 'DIFFERS 1 docs' }], 'documentation differs';
is read_csv('docs.mirrors')->[0]{warning}, '1 other documents or images differ', 'no security warning';

done_testing;
