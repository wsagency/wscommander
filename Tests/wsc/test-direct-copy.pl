#!/usr/bin/perl
use strict;
use warnings;
use Cwd qw(abs_path getcwd);
use Encode qw(encode_utf8);
use File::Temp qw(tempdir tempfile);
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
    $body->($lease);
}

sub selection {
    return scan_selection(open_directory($source, $source), \@_, sub {}, 0)->{shared};
}

sub copy_selection {
    my ($expected, @names) = @_;
    worker($source, $source, $destination, $nested, $worker_share, $expected, @names);
}

sub capture_output {
    my ($work) = @_;
    my ($output) = tempfile(UNLINK => 1, DIR => $root);
    open(my $terminal, '>&', \*STDOUT) or die $!;
    open(STDOUT, '>&', $output) or die $!;
    my $ok = eval { $work->(); 1 };
    my $error = $@;
    open(STDOUT, '>&', $terminal) or die $!;
    enter_directory($original_directory);
    die $error unless $ok;
    seek($output, 0, 0) or die $!;
    return do { local $/; <$output> };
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
        fails_like(sub { worker($source, $source, $destination, $nested, $share, selection($name), $name) },
            qr/Expected SMB share/, 'source Mac refuses a different host spelling');
        ok(!-e "$nested/$name", 'share mismatch leaves the destination empty');
    });
    symlink("$source/$name", "$source/link") or die $!;
    mkdir("$source/folder") or die $!;
    symlink($destination, "$source/folder/nested-link") or die $!;
    POSIX::mkfifo("$source/folder/pipe", 0600) == 0 or die $!;
    for my $case (['link', 'link'], ['folder', 'folder/nested-link'], ['folder', 'folder/pipe']) {
        my ($selection, $unsupported) = @$case;
        with_lease(sub {
            fails_like(sub { copy_selection(selection($name), $name, $selection) },
                qr/Only regular files.*\Q$unsupported\E/, "refuses unsupported $unsupported before any writes");
            ok(!-e "$nested/$name", 'otherwise valid file was not copied');
        });
        unlink("$source/$unsupported") or die $!;
    }
    write_bytes("$source/zero", '');
    my $expected = selection($name, 'zero');
    my $zero_time = (stat("$source/zero"))[9];
    for my $alter (sub { write_bytes("$source/zero", 'x') }, sub { utime($zero_time, $zero_time - 1, "$source/zero") or die $! }) {
        $alter->();
        with_lease(sub {
            fails_like(sub { copy_selection($expected, $name, 'zero') },
                qr/Source does not match/, 'refuses a source with different size or modification time');
            ok(!-e "$nested/$name", 'the source preflight checks every selection before writing');
        });
        write_bytes("$source/zero", '');
        utime($zero_time, $zero_time, "$source/zero") or die $!;
    }
    my $regular_output = capture_output(sub { with_lease(sub { copy_selection($expected, $name, 'zero') }) });
    like($regular_output, qr/^Direct Copy complete\. Copied 2 file\(s\)\.$/m, 'regular copy retains its completion line');
    unlike($regular_output, qr/Verifying destination files/, 'SHA-256 readback is opt-in');
    is(read_file("$nested/$name", length($contents)), $contents, 'worker copies binary contents to nested destination');
    is(read_file("$nested/zero", 1), '', 'worker copies an empty file');
    is(read_file("$source/$name", length($contents)), $contents, 'source is preserved');
    write_bytes("$nested/$name", 'existing');
    with_lease(sub {
        fails_like(sub { copy_selection(selection($name), $name) },
            qr/already exists/, 'worker reports existing file');
    });
    is(read_file("$nested/$name", 8), 'existing', 'existing file is never overwritten');
    unlink("$nested/$name") or die $!;
    symlink("$nested/zero", "$nested/$name") or die $!;
    with_lease(sub {
        fails_like(sub { copy_selection(selection($name), $name) },
            qr/Already exists|File exists|already exists/, 'worker refuses an existing symlink');
    });
    is(read_file("$nested/zero", 1), '', 'existing symlink target is untouched');

    my $tree = encode_utf8("cafe\x{0301} folder");
    my $leaf = encode_utf8("\x{1f4c1} \x{017d}") . "\nchild";
    mkdir($_) or die $! for ("$source/$tree", "$source/$tree/sub", "$source/$tree/sub/empty");
    write_bytes("$source/$tree/sub/$leaf", "\xff\0image");
    write_bytes("$source/mixed", 'text');
    my $output = capture_output(sub {
        with_lease(sub { copy_selection(selection($tree, 'mixed'), $tree, 'mixed') });
    });
    is(read_file("$nested/$tree/sub/$leaf", 10), "\xff\0image", 'copies a nested Unicode name and binary contents');
    ok(-d "$nested/$tree/sub/empty", 'empty descendants are created');
    is(read_file("$nested/mixed", 4), 'text', 'copies a file alongside a selected folder');
    like($output, qr/^Direct Copy complete\. Copied 2 item\(s\)\.$/m, 'folder copy confirms selected items');
    my @progress = $output =~ /^WSC-DIRECT-PROGRESS (\d+) 11$/mg;
    is($progress[0], 0, 'progress starts at zero with the total bytes for the mixed selection');
    is($progress[-1], 11, 'progress reaches the total even for tiny files');
    ok(!grep($progress[$_] <= $progress[$_ - 1], 1 .. $#progress), 'progress increases across the selection');
    with_lease(sub {
        fails_like(sub { copy_selection(selection($tree), $tree) }, qr/already exists/, 'a selected folder never merges into an existing folder');
    });

    mkdir("$source/empty-root") or die $!;
    my $empty_output = capture_output(sub { with_lease(sub { copy_selection(selection('empty-root'), 'empty-root') }) });
    like($empty_output, qr/^WSC-DIRECT-PROGRESS 0 0$/m, 'an empty selected folder reports zero total bytes');
    ok(-d "$nested/empty-root", 'an empty selected folder is created');

    mkdir("$source/stale") or die $!;
    write_bytes("$source/stale/first", 'before');
    my $stale = selection('stale');
    rename("$source/stale/first", "$source/stale/renamed") or die $!;
    with_lease(sub {
        fails_like(sub { copy_selection($stale, 'stale') }, qr/Source does not match/, 'checks nested tree names against the Air fingerprint');
    });
    ok(!-e "$nested/stale", 'changed tree is refused before creating output');
    my $unchanged = selection('stale');
    utime(1_700_000_000, 1_700_000_000, "$source/stale") or die $!;
    with_lease(sub {
        fails_like(sub { copy_selection($unchanged, 'stale') }, qr/Source does not match/, 'checks selected folder modification time');
    });

    my $original_lstat = \&Time::HiRes::lstat;
    {
        local *Time::HiRes::lstat = sub {
            my @stat = $original_lstat->(@_);
            $stat[0]++ if $_[0] eq 'renamed';
            return @stat;
        };
        with_lease(sub {
            fails_like(sub { copy_selection(selection($tree), 'stale') }, qr/crosses a mounted filesystem/, 'refuses a nested mount crossing');
        });
    }

    {
        local *main::filesystem = sub {
            return {'mounted-on' => '/local'} if $_[0][0] eq '-l';
            return {'mounted-on' => $source, name => $actual_share};
        };
        with_lease(sub {
            fails_like(sub { worker($source, $source, $source, "$source/stale", $worker_share, $stale, 'stale') },
                qr/source and destination overlap/, 'refuses a destination within the source');
        });
        with_lease(sub {
            fails_like(sub { worker($source, "$source/stale", $source, $source, $worker_share, $stale, 'renamed') },
                qr/source and destination overlap/, 'refuses a source within the destination');
        });
    }

    my $original_copy_file = \&copy_file;
    {
        my $expected = selection('stale');
        local *main::copy_file = sub {
            write_bytes("$source/stale/renamed", 'changed since preflight');
            return $original_copy_file->(@_);
        };
        with_lease(sub {
            fails_like(sub { copy_selection($expected, 'stale') }, qr/Source changed: stale\/renamed.*partial output/s,
                'refuses changed source metadata after preflight and reports the created folder');
        });
        ok(!-e "$nested/stale/renamed", 'changed file is never opened for output');
    }

    {
        mkdir("$source/displaced") or die $!;
        write_bytes("$source/displaced/file", 'payload');
        my $expected = selection('displaced');
        local *main::copy_file = sub {
            rename("$nested/displaced", "$nested/displaced-old") or die $!;
            mkdir("$nested/displaced") or die $!;
            return $original_copy_file->(@_);
        };
        with_lease(sub {
            fails_like(sub { copy_selection($expected, 'displaced') }, qr/Directory changed: .*displaced.*partial output/s,
                'detects a replaced destination ancestor before writing into either folder');
        });
        ok(!-e "$nested/displaced/file" && !-e "$nested/displaced-old/file", 'descriptor validation prevents writes after destination replacement');
    }

    {
        my $name = 'swapped-before-lstat';
        mkdir("$source/$name") or die $!;
        write_bytes("$source/$name/copied", 'payload');
        mkdir("$nested/populated-replacement") or die $!;
        write_bytes("$nested/populated-replacement/existing", 'rival contents');
        my $expected = selection($name);
        my $swapped;
        local *Time::HiRes::lstat = sub {
            if (!$swapped && $_[0] eq $name && getcwd() eq $nested && -d $name) {
                rename($name, 'original-empty-dir') or die $!;
                rename('populated-replacement', $name) or die $!;
                $swapped = 1;
            }
            return $original_lstat->(@_);
        };
        with_lease(sub {
            fails_like(sub { copy_selection($expected, $name) }, qr/New destination folder was populated or changed.*partial output/s,
                'refuses a populated destination replacement before the first post-mkdir stat');
        });
        ok(!-e "$nested/$name/copied" && !-e "$nested/original-empty-dir/copied", 'replacement is never used for child copies');
        is(read_file("$nested/$name/existing", 14), 'rival contents', 'replacement contents are untouched');
    }

    {
        mkdir("$source/final-check") or die $!;
        my $prior = "$source/final-check/first";
        my $stamp = 1_700_000_000;
        write_bytes($prior, 'old');
        utime($stamp, $stamp, $prior) or die $!;
        write_bytes("$source/final-check/second", 'any');
        my $expected = selection('final-check');
        local *main::copy_file = sub {
            if ($_[0]{name} eq 'second') {
                write_bytes($prior, 'new');
                utime($stamp, $stamp, $prior) or die $!;
                chmod(0400, $prior) == 1 or die $!;
            }
            return $original_copy_file->(@_);
        };
        with_lease(sub {
            fails_like(sub { copy_selection($expected, 'final-check') }, qr/selected source changed during copy.*partial output/s,
                'rechecks an earlier file whose metadata changed with size and mtime preserved');
        });
        is(read_file("$nested/final-check/first", 3), 'old', 'completed output remains after the final source check fails');
    }

    {
        my $name = 'sha-corruption';
        my $contents = 'fresh output';
        my $corrupt = 'wrong output';
        write_bytes("$source/$name", $contents);
        my $expected = selection($name);
        local *main::copy_file = sub {
            my $progress = $_[3];
            my $check = $progress->{check};
            my $checks = 0;
            local $progress->{check} = sub {
                # Simulate an equal-length rewrite between closing the writer and
                # capturing the final metadata used to verify the destination.
                write_bytes("$nested/$name", $corrupt) if ++$checks == 6;
                $check->();
            };
            return $original_copy_file->(@_);
        };
        my $error;
        my $output = capture_output(sub {
            with_lease(sub {
                eval { worker('--verify-sha256', $source, $source, $destination, $nested, $worker_share, $expected, $name); 1 };
                $error = $@;
            });
        });
        like($error, qr/Destination SHA-256 verification failed: sha-corruption.*partial output/s, 'readback rejects equal-length corruption');
        unlike($output, qr/Direct Copy complete/, 'failed SHA-256 readback emits no success marker');
        is(read_file("$nested/$name", length($corrupt)), $corrupt, 'readback failure reports output without modifying it');
    }

    my $original_verify = \&verify_file_sha256;
    {
        my $name = 'sha-delayed-timestamps';
        write_bytes("$source/$name", 'stable bytes');
        my $expected = selection($name);
        my $original_stat = \&Time::HiRes::stat;
        my $original_lstat = \&Time::HiRes::lstat;
        my $refreshed;
        local *main::verify_file_sha256 = sub {
            $refreshed = $_[1]{output};
            return $original_verify->(@_);
        };
        # Simulate delayed publication of the writer's timestamps and the
        # read handle reporting slightly different timestamps for the same inode.
        local *Time::HiRes::lstat = sub {
            my @info = $original_lstat->(@_);
            if ($refreshed && same_identity($refreshed, \@info)) {
                $_ += 0.5 for @info[9, 10];
            }
            return @info;
        };
        local *Time::HiRes::stat = sub {
            my @info = $original_stat->(@_);
            if ($refreshed && same_identity($refreshed, \@info)) {
                $_ += 0.75 for @info[9, 10];
            }
            return @info;
        };
        my $output = capture_output(sub {
            with_lease(sub { worker('--verify-sha256', $source, $source, $destination, $nested, $worker_share, $expected, $name) });
        });
        like($output, qr/^Direct Copy complete\. Copied 1 file\(s\)\.$/m, 'SHA-256 confirms unchanged bytes with delayed SMB timestamps and distinct metadata views');
    }

    {
        my $name = 'sha-permissions-change';
        write_bytes("$source/$name", 'stable bytes');
        my $expected = selection($name);
        local *main::verify_file_sha256 = sub {
            chmod(0400, "$nested/$name") == 1 or die $!;
            return $original_verify->(@_);
        };
        with_lease(sub {
            fails_like(sub { worker('--verify-sha256', $source, $source, $destination, $nested, $worker_share, $expected, $name) },
                qr/Destination changed before SHA-256 verification: sha-permissions-change.*partial output/s,
                'refreshed metadata cannot accept an output permission change');
        });
        is((lstat("$nested/$name"))[2] & 0777, 0400, 'the changed output is left untouched');
    }

    {
        my $name = 'sha-path-replacement';
        write_bytes("$source/$name", 'same bytes');
        my $expected = selection($name);
        local *main::verify_file_sha256 = sub {
            my ($directory, $entry, $check) = @_;
            my $checks = 0;
            return $original_verify->($directory, $entry, sub {
                if (++$checks == 3) {
                    rename("$nested/$name", "$nested/$name-first") or die $!;
                    write_bytes("$nested/$name", 'same bytes');
                }
                $check->();
            });
        };
        with_lease(sub {
            fails_like(sub { worker('--verify-sha256', $source, $source, $destination, $nested, $worker_share, $expected, $name) },
                qr/Destination changed during SHA-256 verification: sha-path-replacement.*partial output/s,
                'readback rejects a replaced name even when both files have the same digest');
        });
        is(read_file("$nested/$name", 10), 'same bytes', 'the replacement is left untouched');
    }

    {
        my $name = 'sha-cancellation';
        write_bytes("$source/$name", $contents);
        my $expected = selection($name);
        my $error;
        my $output = capture_output(sub {
            with_lease(sub {
                my ($lease) = @_;
                local *main::verify_file_sha256 = sub {
                    my ($directory, $entry, $check) = @_;
                    my $checks = 0;
                    return $original_verify->($directory, $entry, sub {
                        if (++$checks == 3) {
                            syswrite($lease, '+') == 1 or die $!;
                            close($lease) or die $!;
                        }
                        $check->();
                    });
                };
                eval { worker('--verify-sha256', $source, $source, $destination, $nested, $worker_share, $expected, $name); 1 };
                $error = $@;
            });
        });
        like($error, qr/SSH control connection closed.*partial output/s, 'accrued heartbeat cannot hide cancellation during SHA-256 readback');
        unlike($output, qr/Direct Copy complete/, 'cancelled SHA-256 readback emits no success marker');
        is(-s "$nested/$name", length($contents), 'written bytes remain after cancelled verification');
    }
}

sub fixture_entry {
    my ($directory, $name) = @_;
    return scan_selection($directory, [$name], sub {}, 1)->{entries}[0];
}

sub fixture_progress {
    my ($entry, $check) = @_;
    return {check => $check, file => 0, files => 1, written => 0, bytes => $entry->{info}[7], created => 0,
        next_update => clock_gettime(CLOCK_MONOTONIC) + 1};
}

{
    local *STDIN;
    pipe(STDIN, my $lease) or die $!;
    my $from = open_directory($source, $source);
    my $entry = fixture_entry($from, $name);
    my $to = open_directory($destination, $destination);
    my $stdin = IO::Select->new(\*STDIN);
    my $last = clock_gettime(CLOCK_MONOTONIC);
    my $checks = 0;
    fails_like(sub {
        copy_file($entry, $from, $to, fixture_progress($entry, sub {
            close($lease) if ++$checks == 4;
            check_lease($stdin, \$last, 0);
        }));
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
    my $entry = fixture_entry($from, $name);
    my $to = open_directory($destination, $destination);
    unlink($name) or die $!;
    my $checks = 0;
    fails_like(sub {
        copy_file($entry, $from, $to, fixture_progress($entry, sub {
            if (++$checks == $disconnect) {
                syswrite($lease, '+') == 1 or die $!;
                close($lease) or die $!;
            }
            check_lease($stdin, \$last, 0);
        }));
    }, qr/incomplete file may remain/, "buffered heartbeat does not hide a disconnect after $operation");
    if ($operation eq 'read') {
        is(-s "$destination/$name", 0, 'cancelled read did not write buffered bytes');
    }
}

{
    my $from = open_directory($source, $source);
    my $entry = fixture_entry($from, $name);
    my $to = open_directory($destination, $destination);
    unlink($name) or die $!;
    my $checks = 0;
    fails_like(sub {
        copy_file($entry, $from, $to, fixture_progress($entry, sub {
            truncate("$source/$name", 9) or die $! if ++$checks == 9;
        }));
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
    my $worker_descriptor_limit;
    local *main::execute_ssh = sub {
        my ($alias, $command) = @_;
        $command = "ulimit -Sn $worker_descriptor_limit && $command 2>&1" if defined $worker_descriptor_limit;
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

    my $mirror = "$root/source Mac mirror";
    my $many = 'large-folder';
    mkdir($_) or die $! for ($mirror, "$source/$many", "$mirror/$many");
    my $stamp = 1_700_000_000;
    for my $index (1 .. 600) {
        my $file = sprintf('%04d-', $index) . ('long file name ' x 7);
        for my $location ($source, $mirror) {
            write_bytes("$location/$many/$file", '');
            utime($stamp, $stamp, "$location/$many/$file") or die $!;
        }
    }
    my $nfc = encode_utf8("caf\x{e9}");
    my $nfd = encode_utf8("cafe\x{301}");
    write_bytes("$source/$many/$nfd", 'on the Air share');
    write_bytes("$mirror/$many/$nfc", 'worker-side data');
    utime($stamp, $stamp, "$source/$many/$nfd", "$mirror/$many/$nfc") == 2 or die $!;
    utime($stamp, $stamp, "$source/$many", "$mirror/$many") == 2 or die $!;
    write_bytes($route_path, encode_json({%route, sourceMacFolder => $mirror}));

    local *main::filesystem = sub {
        return {'mounted-on' => $source, name => $source_share} if getcwd() eq $source;
        return {'mounted-on' => $destination, name => $share} if getcwd() eq $nested;
        return {};
    };
    my $helper = "$FindBin::Bin/../../Sources/wsc/wsc-direct-copy";
    my $original_read_file = \&read_file;
    local *main::read_file = sub {
        my $data = $original_read_file->(@_);
        if ($_[0] eq $helper) {
            # Only mount inspection is replaced in the spawned worker. The shell
            # bootstrap, fingerprint, lease and completion check all run as shipped.
            my $mount = shell_quote($destination);
            my $expected = shell_quote($actual_share);
            $data =~ s/sub filesystem \{/sub filesystem {
                return { 'mounted-on' => '\/local' } if \$_[0][0] eq '-l';
                return { 'mounted-on' => $mount, name => $expected };
            }
            sub fixture_unused_filesystem {/ or die 'Missing worker mount check';
        }
        return $data;
    };
    my $original_run_ssh = \&run_ssh;
    my $bootstrap;
    local *main::run_ssh = sub {
        $bootstrap = $_[1];
        return $original_run_ssh->(@_);
    };
    my $status;
    my $large_output = capture_output(sub { $status = client('--verify-sha256', $route_path, $source, $nested, "$source/$many") });
    ok(length($bootstrap) < 48 * 1024, 'recursive metadata fits in the SSH bootstrap argument');
    unlike($bootstrap, qr/long file name|worker-side data|on the Air share/, 'nested names and payload stay out of the SSH argument');
    like($bootstrap, qr/'--worker' '--verify-sha256'/, 'client forwards SHA-256 verification to the source worker');
    is($status, 0, 'client recognizes the spawned recursive worker completion');
    is(read_file("$nested/$many/$nfc", 16), 'worker-side data', 'matching Unicode spellings copy from source Mac even with different Air payload');
    unlike($large_output, qr/worker-side data|on the Air share/, 'payload stays off SSH output');
    like($large_output, qr/^WSC-DIRECT-PROGRESS 16 16$/m, 'spawned worker confirms cumulative byte progress');
    like($large_output, qr/^Verifying destination files with SHA-256\.$/m, 'spawned worker completes SHA-256 readback');

    my $deep = 'deep-tree';
    my @components = ($deep, ('d') x 129);
    for my $base ($source, $mirror) {
        my $path = $base;
        my @directories;
        for my $component (@components) {
            $path .= "/$component";
            mkdir($path) or die $!;
            push @directories, $path;
        }
        write_bytes("$path/bottom", 'end');
        utime($stamp, $stamp, @directories, "$path/bottom") == @directories + 1 or die $!;
    }
    $worker_descriptor_limit = 256;
    my $low = capture_output(sub { $status = client($route_path, $source, $nested, "$source/$deep") });
    is($status, 1, 'worker fails the deep tree under a 256-descriptor soft limit');
    like($low, qr/needs 262 more open file descriptors.*No files or folders were created/, 'capacity failure identifies the descriptor limit before copy');
    ok(!-e "$nested/$deep", 'descriptor shortage leaves no partial tree');
    $worker_descriptor_limit = 262;
    my $already_open = capture_output(sub { $status = client($route_path, $source, $nested, "$source/$deep") });
    is($status, 1, 'a limit equal to the traversal peak does not leave room for descriptors already open');
    like($already_open, qr/needs 262 more open file descriptors.*No files or folders were created/, 'budget includes already-open descriptors');
    ok(!-e "$nested/$deep", 'already-open descriptors are counted before output');
    $worker_descriptor_limit = 512;
    my $high = capture_output(sub { $status = client($route_path, $source, $nested, "$source/$deep") });
    is($status, 0, 'worker copies the same tree under a 512-descriptor soft limit');
    like($high, qr/^Direct Copy complete\. Copied 1 item\(s\)\.$/m, 'higher capacity yields a confirmed completion');
    is(read_file($nested . '/' . join('/', @components) . '/bottom', 3), 'end', 'the deepest copied leaf matches');
}

done_testing();
