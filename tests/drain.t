#!/usr/bin/env perl
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use POSIX qw(WNOHANG _exit);
use Test::More;
use Time::HiRes qw(sleep time);

my $cli = abs_path("$FindBin::Bin/../bin/servitor");
my $dir = tempdir(CLEANUP=>1);
local $ENV{XDG_STATE_HOME} = "$dir/state";
local $ENV{DRAIN_FIXTURE} = $dir;
local $ENV{PATH} = "$dir:$ENV{PATH}";
my %children;
END {
    kill 'TERM', keys %children if %children;
    chdir '/';
}
chdir $dir or die $!;

sub put {
    my ($file,$text) = @_;
    open my $fh,'>',$file or die "$file: $!";
    print {$fh} $text;
    close $fh or die "$file: $!";
}
sub call {
    open my $fh,'-|',$cli,@_ or die "@_: $!";
    my $value = decode_json(scalar <$fh>);
    close $fh or die "@_ failed";
    return $value;
}
sub wait_for {
    my ($description,$condition) = @_;
    my $deadline = time + 25;
    while (time < $deadline) {
        return if $condition->();
        sleep .1;
    }
    die "Timed out: $description";
}
sub spawn {
    my ($log,@args) = @_;
    my $pid = fork() // die $!;
    if (!$pid) {
        open STDOUT,'>',$log or _exit(1);
        open STDERR,'>&',\*STDOUT or _exit(1);
        exec $cli,@args or _exit(1);
    }
    $children{$pid} = 1;
    return $pid;
}
sub await_exit {
    my ($pid) = @_;
    my $status;
    wait_for("child $pid exits", sub {
        return 0 unless waitpid($pid,WNOHANG) == $pid;
        $status = $? >> 8;
        delete $children{$pid};
        return 1;
    });
    return $status;
}
sub start_visit {
    my ($id) = @_;
    call(qw(workflow instance start --id),$id,qw(--definition drain-fixture --revision 1));
}
sub state { return call(qw(workflow instance show --id),$_[0])->{state} }

put('definition.json',encode_json({
    initial=>'working', states=>[qw(working done)], terminal=>['done'], transitions=>[
        {name=>'finish',from=>'working',to=>'done',requires=>['receipt']},
    ],
}));
put('executor',<<'EXECUTOR');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
my $request = decode_json(do { local $/; <STDIN> });
my $path = "$ENV{DRAIN_FIXTURE}/$request->{instance}";
open my $marker,'>',"$path.started" or die $!;
close $marker;
for (1..300) {
    if (-e "$path.release") {
        print encode_json({outcome=>'ok',refs=>{receipt=>'retained'}}),"\n";
        exit 0;
    }
    select undef,undef,undef,.1;
}
die "Executor never released\n";
EXECUTOR
chmod 0700, 'executor' or die $!;
put('policy.json',encode_json({definition=>'drain-fixture',
    states=>{working=>{executor=>"$dir/executor",outcomes=>{ok=>'finish'}}}}));
call(qw(workflow definition publish --id drain-fixture --expected 0 --file definition.json));
start_visit('held');
my $controller = spawn('controller.log',qw(run --policy policy.json));
wait_for('executor starts',sub { -e 'held.started' });
my $drain = spawn('drain.log','drain');
wait_for('dispatch is paused by drain',sub { call('status')->{draining} });
start_visit('later');
ok(kill(0,$controller),'controller stays up while the executor is held');
ok(kill(0,$drain),'drain waits for the executor');
put('held.release','');
is(await_exit($drain),0,'drain finishes');
is(await_exit($controller),0,'controller exits after draining');
is(state('held'),'done','the executor result advanced the workflow before exit');
is(call(qw(workflow transition history --id held))->{refs}{receipt},'retained','the result is durably recorded');
ok(!-e 'later.started','no new executor started during drain');
ok(call('status')->{paused},'project remains paused');
is(call('step')->{status},'drained','ordinary steps respect the completed drain');

call('resume');
my $second = spawn('second.log',qw(run --policy policy.json));
wait_for('queued work starts after resume',sub { -e 'later.started' });
kill 'TERM',$second;
is(await_exit($second),0,'ordinary shutdown still works with a detached executor');
my $replacement = spawn('replacement.log','drain');
wait_for('standalone drain is active',sub { call('status')->{draining} });
ok(kill(0,$replacement),'standalone drain waits for a job left by a stopped controller');
put('later.release','');
is(await_exit($replacement),0,'standalone drain reconciles without the foreground controller');
is(state('later'),'done','the detached executor result advanced the workflow');

call('resume');
make_path('.servitor/providers');
put('at',<<'AT');
#!/bin/sh
set -eu
cat > "$DRAIN_FIXTURE/scheduled-job"
env -0 > "$DRAIN_FIXTURE/scheduled-env"
echo 'job 1 at now' >&2
AT
put('.servitor/providers/drain-fixture',<<'PROVIDER');
#!/bin/sh
set -eu
cat >/dev/null
printf '%s\n' '{"outcome":"ok","refs":{"receipt":"scheduled result"}}' > "$SERVITOR_RESULT_FILE"
PROVIDER
chmod 0700, 'at', '.servitor/providers/drain-fixture' or die $!;
put('scheduled.json',encode_json({definition=>'drain-fixture',
    states=>{working=>{provider=>'drain-fixture',outcomes=>{ok=>'finish'}}}}));
start_visit('scheduled');
my $scheduler_controller = spawn('scheduler-controller.log',qw(run --policy scheduled.json));
wait_for('scheduler receipt recorded',sub {
    return 0 unless -s 'scheduled-job';
    return (call(qw(action list --instance scheduled))->{state} // '') eq 'running';
});
my $scheduled = call(qw(action list --instance scheduled))->{data}{run_id};
is(call(qw(run show),$scheduled)->{state},'queued','the dispatched run is queued at the scheduler');
my $scheduler_drain = spawn('scheduler-drain.log','drain');
wait_for('scheduler drain is active',sub { call('status')->{draining} });
ok(kill(0,$scheduler_drain),'the drain waits for a dispatched job that has yet to start');
{
    open my $environment,'<','scheduled-env' or die $!;
    my $variables = do { local $/; <$environment> };
    close $environment or die $!;
    local %ENV = map { split /=/, $_, 2 } split /\0/, $variables;
    is(system('sh','scheduled-job'),0,'scheduler executes the previously accepted job');
}
is(await_exit($scheduler_drain),0,'drain finishes after the scheduled receipt');
is(await_exit($scheduler_controller),0,'controller exits after recording scheduled work');
is(call(qw(workflow transition history --id scheduled))->{refs}{receipt},'scheduled result','retains the scheduled result in the workflow');

done_testing();
