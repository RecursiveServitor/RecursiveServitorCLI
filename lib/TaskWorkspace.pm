package TaskWorkspace;
use strict;
use warnings;
use File::Temp qw(tempfile);
use File::Path qw(make_path);
use Fcntl qw(:flock);
use JSON::PP;
use Runs;
use ProjectScope;
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use ServitorRunner;

# Project configuration is read at first assignment and pinned to the task.
sub configuration {
    my ($override) = @_;
    my $root = Runs::project();
    my $scope = ProjectScope::key();
    $root = $1 if $scope =~ /^dir:(.+)\z/s;
    if ($scope =~ /^git:(.+)\z/s) {
        open my $git,'-|','git','--git-dir',$1,'worktree','list','--porcelain','-z' or die $!;
        local $/;
        my $listing = <$git>;
        close $git or die "Cannot locate control checkout\n";
        ($root) = $listing =~ /\Aworktree ([^\0]+)\0/ or die "Missing control checkout\n";
    }
    my $file = "$root/.recursive-servitor/workspace.json";
    my $cfg = -e $file ? ServitorRunner::read_record($file) : {};
    die "Invalid workspace configuration in $file\n" unless ref($cfg) eq 'HASH';
    my %allowed = map { $_ => 1 } qw(provider options source source_ref revision_ref);
    die "Unknown workspace configuration field in $file\n" if grep { !$allowed{$_} } keys %$cfg;
    die "Choose source or source_ref in $file\n" if defined($cfg->{source}) && defined($cfg->{source_ref});
    my $name = $override // $cfg->{provider} // ($scope =~ /^git:/ ? 'git' : undef);
    die "Configure a workspace provider in $file for this project\n" unless defined($name) && length($name) && !ref($name);
    my $path = $name =~ m{^/} ? $name : $name =~ m{/} ? "$root/$name"
        : dirname(__FILE__) . "/../workspace-providers/$name";
    my $provider = abs_path($path);
    die "Unknown workspace provider $name\n" unless $provider && -f $provider && -x _;
    my $options = defined($override) && defined($cfg->{provider}) && $cfg->{provider} ne $override ? {} : $cfg->{options} // {};
    die "Invalid workspace provider options\n" unless ref($options) eq 'HASH';
    die "Reserved workspace option\n" if grep { exists $options->{$_} } qw(task revision source candidate_key);
    return {%$cfg,provider=>$provider,options=>$options,project_dir=>$root};
}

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
