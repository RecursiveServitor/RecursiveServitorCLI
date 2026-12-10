package ServitorRunner;

use strict;
use warnings;
use Encode qw(encode_utf8);
use Fcntl qw(:flock);
use File::Basename qw(dirname);
use ExecutionResult;
use File::Path qw(make_path);
use File::Temp qw(tempfile);
use IO::Handle;
use JSON::PP;
use POSIX qw(_exit setsid);
use Runs;

my $json = JSON::PP->new->utf8->canonical;

sub publish {
    my ($dir, $file, $row) = @_;
    my ($fh, $tmp) = tempfile(DIR => $dir);
    print {$fh} $json->encode($row), "\n" or die "Write $tmp: $!\n";
    $fh->sync or die "Sync $tmp: $!\n";
    close $fh or die "Close $tmp: $!\n";
    rename $tmp, "$dir/$file" or die "Publish $file: $!\n";
    open my $directory, '<', $dir or die "Open $dir: $!\n";
    $directory->sync or die "Sync $dir: $!\n";
}

sub read_record {
    my ($path) = @_;
    return unless -f $path;
    open my $fh, '<:raw', $path or die "$path: $!\n";
    local $/;
    return decode_json(<$fh>);
}

sub observe {
    my ($dir) = @_;
    my $result = read_record("$dir/result.json");
    return {state => 'finished', result => $result} if $result;
    my $start = read_record("$dir/started.json");
    unless ($start) {
        if (open my $lock, '<', "$dir/launch.lock") {
            return {state => 'running'} unless flock($lock, LOCK_EX | LOCK_NB);
            $result = read_record("$dir/result.json");
            return {state => 'finished', result => $result} if $result;
            $start = read_record("$dir/started.json");
        }
        return {state => 'pending'} unless $start;
    }
    return {state => 'running'} if Runs::identity($start->{pid}) eq $start->{identity};
    # Recheck after the process identity lookup to avoid mistaking a normal exit for a lost one.
    $result = read_record("$dir/result.json");
    return $result ? {state => 'finished', result => $result} : {state => 'unknown'};
}

sub component_row {
    my ($tool,@args) = @_;
    @args = map { utf8::is_utf8($_) ? encode_utf8($_) : $_ } @args;
    open my $fh, '-|', dirname(__FILE__) . "/../$tool", @args or die "Inspect $tool: $!\n";
    local $/;
    my $out = <$fh>;
    close $fh or die "Inspect $tool failed\n";
    return defined $out ? decode_json($out) : undef;
}

sub dispatch_is_current {
    my ($request) = @_;
    my $visit = component_row('workflow','instance','show','--id',$request->{instance});
    my $claim = component_row('queue','first','--id',$request->{queue_id},
        '--claim-token',$request->{launch_id});
    if ($request->{task}) {
        return 0 unless component_row('telos','work','show','--id',$request->{task})->{state} eq 'open';
    }
    return $visit->{sequence} == $request->{sequence} && $claim;
}

sub run_once {
    my ($dir, $request) = @_;
    my $writer;
    if ($request->{workspace_gate}) {
        $ENV{SERVITOR_WORKSPACE_GATE} = $dir;
        $ENV{SERVITOR_CONTROL_PROJECT} = $request->{control_project};
        open $writer,'>>',"$dir/writer.lock" or die $!;
        flock($writer,LOCK_EX) or die $!;
        return if -f "$dir/closed.json";
    }
    chdir $request->{cwd} or die "Executor directory: $!\n";
    unless (dispatch_is_current($request)) {
        publish($dir, 'result.json', {outcome => 'dispatch_superseded', refs => {}});
        return;
    }
    my $identity = Runs::identity($$);
    die "Cannot observe runner identity\n" unless length $identity;
    publish($dir, 'started.json', {pid => $$, identity => $identity});

    open STDIN, '<', "$dir/request.json" or die "Executor input: $!\n";
    open STDOUT, '>', "$dir/stdout" or die "Executor output: $!\n";
    open STDERR, '>>', "$dir/log" or die "Executor log: $!\n";
    my $exit = system { $request->{executor} } $request->{executor};
    my $result;
    if ($exit == 0) {
        $result = eval { ExecutionResult::read_result("$dir/stdout") };
    }
    unless ($result) {
        $result = {outcome => 'executor_error', refs => {}, wait_status => $exit, log => "$dir/log"};
    }
    $result->{role_bundle_digest} = $request->{role_binding}{digest} if $request->{role_binding};
    publish($dir, 'result.json', $result);
}

sub launch {
    my ($dir, $request, @controller_locks) = @_;
    make_path($dir);
    # The caller serializes launch requests; the detached wrapper fences executor entry.
    my $stored = read_record("$dir/request.json");
    die "Launch identity conflict\n" if $stored && $json->encode($stored) ne $json->encode($request);
    publish($dir, 'request.json', $request) unless $stored;
    open my $lock, '>>', "$dir/launch.lock" or die "Launch lock: $!\n";
    return unless flock($lock, LOCK_EX | LOCK_NB);
    return if -f "$dir/started.json" || -f "$dir/result.json";

    my $pid = fork();
    die "Fork runner: $!\n" unless defined $pid;
    if (!$pid) {
        for my $controller_lock (grep { defined } @controller_locks) {
            close $controller_lock or _exit(1);
        }
        $SIG{TERM} = $SIG{INT} = 'DEFAULT';
        setsid() != -1 or _exit(1);
        open STDIN, '<', '/dev/null' or _exit(1);
        open STDOUT, '>', '/dev/null' or _exit(1);
        open STDERR, '>>', "$dir/log" or _exit(1);
        eval { run_once($dir, $request); 1 } or print STDERR $@;
        _exit(0);
    }
    return $pid;
}

1;
