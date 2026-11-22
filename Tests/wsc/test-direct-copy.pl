#!/usr/bin/perl
use strict;
use warnings;
use Cwd qw(abs_path getcwd);
use Encode qw(encode_utf8);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP qw(encode_json);
use Test::More import => [qw(is is_deeply ok like unlike done_testing)];
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

require "$FindBin::Bin/../../Sources/wsc/wsc-direct-copy";

my $root = abs_path(tempdir(CLEANUP => 1));
my $source = "$root/source";
my $destination = "$root/dest with spaces";
my $nested = "$destination/nested";
mkdir($_) or die $! for ($source, $destination, $nested);
my $original_directory = directory_handle('.');
my $share = '//nas.local/Share';
my $source_share = '//source.local/Downloads';
my $actual_share = '//account@nas._smb._tcp.local/Share';
my $worker_share = '//nas._smb._tcp.local/Share';
my $route_path = "$root/route.json";
my %route = (
    schemaVersion => 1,
    sshAlias => 'fixture-mac',
    sourceMount => $source,
    sourceShare => $source_share,
    destinationMount => $destination,
    destinationShare => $share,
    sourceMacFolder => $source,
    sourceMacDestinationMount => $destination,
    sourceMacDestinationShare => $worker_share,
);

sub write_bytes {
    my ($path, $bytes) = @_;
    open(my $file, '>:raw', $path) or die $!;
    print {$file} $bytes or die $!;
    close($file) or die $!;
}

sub fails_like {
    my ($attempt, $message, $description) = @_;
    eval { $attempt->(); 1 };
    like($@, $message, $description);
    enter_directory($original_directory);
}

write_bytes($route_path, encode_json(\%route));
is_deeply(route_from_file($route_path), \%route, 'separate client and source Mac share spellings');
is_deeply(parse_filesystem("Filesystem 512-blocks Used Available Capacity Mounted on\n$actual_share    200  100  100  50%  $destination\n"),
    {name => $actual_share, 'mounted-on' => $destination}, 'parses Darwin df without truncating a mount path containing spaces');
for my $bad (['sshAlias', '-oProxyCommand=unsafe', qr/plain SSH host alias/],
             ['sourceShare', '//account@source.local/Downloads', qr/without an account/],
             ['sourceMacDestinationShare', '//nas.local/Wrong', qr/same share/],
             ['sourceMacFolder', "$root/../source", qr/Invalid route path/],
             ['schemaVersion', 2, qr/Unsupported route schemaVersion/]) {
    my ($key, $value, $message) = @$bad;
    write_bytes($route_path, encode_json({%route, $key => $value}));
    fails_like(sub { route_from_file($route_path) }, $message, "refuses invalid $key");
}
write_bytes($route_path, encode_json(\%route));

fails_like(sub { relative_to("$source-other/child", $source) }, qr/outside/, 'refuses sibling path prefix');
fails_like(sub { selected_names($source, "$source/folder/file") }, qr/directly inside/, 'refuses selection outside source pane folder');
fails_like(sub { selected_names($source, "$source/file", "$source/file") }, qr/distinct/, 'refuses repeated items');
symlink($nested, "$destination/link") or die $!;
fails_like(sub { open_directory($destination, "$destination/link") }, qr/symlinks/, 'refuses symlink destination component');

my $name = '-' . encode_utf8("\x{017d} video") . " ' \n; \$(touch INJECTED).mkv";
my $contents = ("\0\xffpayload\n" x 250_000) . 'end';
write_bytes("$source/$name", $contents);
{
    local @ENV{qw(PERL5OPT PERL5LIB PERLLIB PERL_UNICODE PERLIO)} = ('-MFixtureDoesNotExist', $root, $root, 'I', ':utf8');
    my $command = remote_perl() . ' -e ' . shell_quote(q{
        die 'Perl environment leaked' if grep { exists $ENV{$_} } qw(PERL5OPT PERL5LIB PERLLIB PERL_UNICODE PERLIO);
        print $ARGV[0];
    }) . ' -- ' . shell_quote($name);
    open(my $shell, '-|', '/bin/zsh', '-fc', $command) or die $!;
    is(do { local $/; <$shell> }, $name, 'remote shell quoting preserves arbitrary filename bytes in a hostile Perl environment');
    ok(close($shell), 'quoted command exits cleanly');
}
ok(!-e "$source/INJECTED", 'fixture did not execute filename syntax');

chdir($destination) or die $!;
fails_like(sub { verify_smb($destination, $worker_share) }, qr/Expected SMB share/, 'actual df rejects an unmounted directory');
fails_like(sub { client($route_path, $source, $nested, "$source/$name") }, qr/Expected SMB share/, 'client refuses unmounted source before SSH');
ok(!-e "$nested/$name", 'unmounted directory was not written');

sub with_lease {
    my ($body) = @_;
    local *STDIN;
    pipe(STDIN, my $lease) or die $!;
    syswrite($lease, '+') or die $!;
    $body->();
}

sub selection {
    return map { ($_, selection_signature([lstat("$source/$_")])) } @_;
}

{
    no warnings qw(redefine once);
    local *main::filesystem = sub {
        my ($filter) = @_;
        return {'mounted-on' => '/local'} if $filter->[0] eq '-l' && getcwd() eq $source;
        return {'mounted-on' => $destination, name => $actual_share} if getcwd() eq $nested;
        return {};
    };
    with_lease(sub {
        fails_like(sub { worker($source, $source, $destination, $nested, $share, selection($name)) },
            qr/Expected SMB share/, 'source Mac refuses a different host spelling');
        ok(!-e "$nested/$name", 'share mismatch leaves the destination empty');
    });
    symlink("$source/$name", "$source/link") or die $!;
    mkdir("$source/folder") or die $!;
    for my $unsupported ('link', 'folder') {
        with_lease(sub {
            fails_like(sub { worker($source, $source, $destination, $nested, $worker_share, selection($name, $unsupported)) },
                qr/Only regular files/, 'unsupported selection fails before any writes');
            ok(!-e "$nested/$name", 'otherwise valid file was not copied');
        });
    }
    write_bytes("$source/zero", '');
    my @zero = lstat("$source/zero");
    for my $changed ("1:$zero[9]", '0:' . ($zero[9] - 1)) {
        with_lease(sub {
            fails_like(sub { worker($source, $source, $destination, $nested, $worker_share, selection($name), 'zero', $changed) },
                qr/Source does not match/, 'refuses a source with different size or modification time');
            ok(!-e "$nested/$name", 'the source preflight checks every selection before writing');
        });
    }
    with_lease(sub { worker($source, $source, $destination, $nested, $worker_share, selection($name, 'zero')) });
    enter_directory($original_directory);
    is(read_file("$nested/$name", length($contents)), $contents, 'worker copies binary contents to nested destination');
    is(read_file("$nested/zero", 1), '', 'worker copies an empty file');
    is(read_file("$source/$name", length($contents)), $contents, 'source is preserved');
    write_bytes("$nested/$name", 'existing');
    with_lease(sub {
        fails_like(sub { worker($source, $source, $destination, $nested, $worker_share, selection($name)) },
            qr/already exists/, 'worker reports existing file');
    });
    is(read_file("$nested/$name", 8), 'existing', 'existing file is never overwritten');
    unlink("$nested/$name") or die $!;
    symlink("$nested/zero", "$nested/$name") or die $!;
    with_lease(sub {
        fails_like(sub { worker($source, $source, $destination, $nested, $worker_share, selection($name)) },
            qr/Already exists|File exists|already exists/, 'worker refuses an existing symlink');
    });
    is(read_file("$nested/zero", 1), '', 'existing symlink target is untouched');
}

{
    local *STDIN;
    pipe(STDIN, my $lease) or die $!;
    my $from = open_directory($source, $source);
    my ($info) = regular_files($name);
    my $to = open_directory($destination, $destination);
    my $stdin = IO::Select->new(\*STDIN);
    my $last = clock_gettime(CLOCK_MONOTONIC);
    my $checks = 0;
    fails_like(sub {
        copy_file($name, $info, 1, 1, sub {
            close($lease) if ++$checks == 4;
            check_lease($stdin, \$last, 0);
        }, $from, $to);
    }, qr/incomplete file may remain/, 'disconnect interrupts a copy between chunks and reports the partial file');
    is(-s "$destination/$name", 1024 * 1024, 'copy stops after the first chunk');
}

for my $scenario ([3, 'read'], [9, 'sync'], [10, 'close']) {
    my ($disconnect, $operation) = @$scenario;
    local *STDIN;
    pipe(STDIN, my $lease) or die $!;
    my $stdin = IO::Select->new(\*STDIN);
    my $last = clock_gettime(CLOCK_MONOTONIC);
    my $from = open_directory($source, $source);
    my ($info) = regular_files($name);
    my $to = open_directory($destination, $destination);
    unlink($name) or die $!;
    my $checks = 0;
    fails_like(sub {
        copy_file($name, $info, 1, 1, sub {
            if (++$checks == $disconnect) {
                syswrite($lease, '+') == 1 or die $!;
                close($lease) or die $!;
            }
            check_lease($stdin, \$last, 0);
        }, $from, $to);
    }, qr/incomplete file may remain/, "buffered heartbeat does not hide a disconnect after $operation");
    if ($operation eq 'read') {
        is(-s "$destination/$name", 0, 'cancelled read did not write buffered bytes');
    }
}

{
    my $from = open_directory($source, $source);
    my ($info) = regular_files($name);
    my $to = open_directory($destination, $destination);
    unlink($name) or die $!;
    my $checks = 0;
    fails_like(sub {
        copy_file($name, $info, 1, 1, sub { truncate($name, 9) or die $! if ++$checks == 9 }, $from, $to);
    }, qr/incomplete file may remain/, 'a concurrent truncate cannot report a successful copy');
}

my $ssh_config = "$root/ssh_config";
write_bytes($ssh_config, <<'CONFIG');
Host fixture-mac
    HostName fixture-mac.invalid
    StrictHostKeyChecking no
    ForwardAgent yes
    ForwardX11 yes
    LocalForward 127.0.0.1:9999 127.0.0.1:9998
    ProxyCommand false
    ControlMaster auto
CONFIG
open(my $ssh, '-|', '/usr/bin/ssh', '-G', '-F', $ssh_config, ssh_options(), '--', 'fixture-mac', 'fixture') or die $!;
my $effective = do { local $/; <$ssh> };
ok(close($ssh), 'SSH accepts the helper options without opening a connection');
like($effective, qr/^stricthostkeychecking (?:yes|true)$/m, 'strict host key checking overrides alias options');
like($effective, qr/^forwardagent no$/m, 'SSH agent forwarding is disabled');
like($effective, qr/^forwardx11 no$/m, 'X11 forwarding is disabled');
unlike($effective, qr/^localforward|^proxycommand (?!none$)/m, 'port forwarding and proxy are disabled');

{
    no warnings qw(redefine once);
    local *main::execute_ssh = sub {
        my ($alias, $command) = @_;
        exec('/bin/zsh', '-fc', $command) or die $!;
    };
    my $confirm = '/usr/bin/perl -e ' . shell_quote(q{
        die "Fixture could not read heartbeat: $!\n" unless sysread(STDIN, my $pulse, 1);
        die "Fixture received unexpected heartbeat: $pulse\n" unless $pulse eq '+';
        print "Direct Copy complete. Copied 1 file(s).\n";
    });
    is(run_ssh('fixture-mac', $confirm, 1),
        0, 'client keeps the control channel open and confirms the worker result');
    is(run_ssh('fixture-mac', 'exit 7', 1), 7, 'client preserves worker failure status');
    fails_like(sub { run_ssh('fixture-mac', 'exit 0', 1) }, qr/before confirming the result/,
        'SSH success alone cannot report a successful copy');
}

done_testing();
