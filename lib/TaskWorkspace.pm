package TaskWorkspace;
use strict;
use warnings;
use File::Temp qw(tempfile);
use File::Path qw(make_path);
use Fcntl qw(:flock);
use JSON::PP;
use Runs;
use ServitorRunner;

# Provider stdout is one receipt. Keep stderr available as the controller blocker.
sub invoke {
    my ($config,$op,$request) = @_;
    my ($in) = tempfile(UNLINK=>1);
    print {$in} encode_json($request);
    seek($in,0,0) or die $!;
    my ($err) = tempfile(UNLINK=>1);
    my $pid = open my $out, '-|';
    die "fork: $!" unless defined $pid;
    unless ($pid) {
        open STDIN,'<&',$in or die $!;
        open STDERR,'>&',$err or die $!;
        chdir $config->{project_dir} or die $!;
        exec 'timeout','-k','2','60',$config->{provider},$op or die $!;
    }
    local $/;
    my $response = <$out>;
    unless (close $out) {
        seek($err,0,0);
        die "Workspace $op failed: " . (<$err> // '') . "\n";
    }
    return decode_json($response);
}

# Admission and run creation share the submit.lock. The writer lock covers actual
# execution, including a detached local runner between its final guard and exit.
sub drain {
    my ($dir) = @_;
    make_path($dir);
    open my $submit,'>>',"$dir/submit.lock" or die $!;
    return unless flock($submit,LOCK_EX|LOCK_NB);
    open my $writer,'>>',"$dir/writer.lock" or die $!;
    return unless flock($writer,LOCK_EX|LOCK_NB);
    if (-f $Runs::db && @{Runs::query(1,"SELECT 1 FROM sqlite_master WHERE name='workspace_runs'")}) {
        my $gate = Runs::quote_sql($dir);
        return if @{Runs::query(1,"SELECT 1 FROM workspace_runs w JOIN runs r ON r.id=w.run
            WHERE w.gate=$gate AND r.state NOT IN ('finished','stopped','failed','rejected') LIMIT 1")};
    }
    ServitorRunner::publish($dir,'closed.json',{closed=>1}) unless -f "$dir/closed.json";
    return 1;
}
1;
