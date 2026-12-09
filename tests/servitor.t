#!/usr/bin/env perl
use strict;
use warnings;
use File::Copy qw(copy);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use POSIX qw(_exit);
use Test::More;
use Time::HiRes qw(sleep time);

my $cli = "$FindBin::Bin/../bin/recursive-servitor";
my $definition = "$FindBin::Bin/../docs/delivery-workflow.json";
my $tmp = tempdir(CLEANUP => 1);
local $ENV{XDG_STATE_HOME} = "$tmp/state";
local $ENV{SERVITOR_FIXTURE} = $tmp;

sub output {
    open my $fh, '-|', @_ or die $!;
    local $/;
    my $out = <$fh> // '';
    close $fh or die "@_ failed\n";
    return $out;
}
sub cli {
    return map { decode_json($_) } split /\n/, output($cli, @_);
}
sub one { my ($row) = cli(@_); return $row; }
sub servitor { return one('servitor', @_); }
sub write_file {
    my ($path,$body) = @_;
    open my $fh, '>:raw', $path or die $!;
    print {$fh} $body;
    close $fh or die $!;
}
sub git_ok { system('git', @_) == 0 or die "git @_\n"; }

git_ok('init','-q',"$tmp/repo");
chdir "$tmp/repo" or die $!;
git_ok('config','user.name','Test');
git_ok('config','user.email','test@example.org');
git_ok('commit','-qm','baseline','--allow-empty');
git_ok('branch','delivered');
git_ok('commit','-qm','candidate A','--allow-empty');
my $a = output('git','rev-parse','HEAD'); chomp $a;
git_ok('commit','-qm','candidate B','--allow-empty');
my $b = output('git','rev-parse','HEAD'); chomp $b;
git_ok('commit','-qm','candidate C','--allow-empty');
my $c = output('git','rev-parse','HEAD'); chomp $c;
write_file("$tmp/candidates",encode_json([$a,$b,$c]));
write_file("$tmp/body.md","# Task\nExpected behavior.\n");
my $spec = one('telos','spec','publish','--title','Delivery','--body-file',"$tmp/body.md");
my $work = one('telos','work','create','--spec-id',$spec->{id},'--spec-revision',1,
    '--instructions-file',"$tmp/body.md",'--criteria-file',"$tmp/body.md");
write_file("$tmp/work",encode_json($work->{ref}));

my $executor = "$tmp/executor";
write_file($executor, <<'EXECUTOR');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
sub doc { open my $fh,'<',$_[0] or die $!; local $/; return decode_json(<$fh>) }
local $/;
my $input = decode_json(<STDIN>);
my $root = $ENV{SERVITOR_FIXTURE};
my $candidates = doc("$root/candidates");
my ($visit,$refs) = @$input{qw(visit refs)};
open my $log, '>>', "$root/executions" or die $!;
print {$log} "$input->{launch_id}\n";
close $log or die $!;
my ($outcome,$outputs) = ('ok',{});
if ($visit eq 'specification') { $outputs = {spec=>'spec:1'} }
elsif ($visit eq 'writing_tests') { $outputs = {suite=>'suite:1'} }
elsif ($visit eq 'defining_work') { $outputs = {work=>doc("$root/work"),suite=>$refs->{suite}} }
elsif ($visit eq 'implementing') {
    die "lost pinned work" unless $input->{work}{instructions} =~ /Expected behavior/;
    die "lost review findings" if ($refs->{candidate} // '') eq $candidates->[1] && !$refs->{findings};
    my $index = !$refs->{candidate} ? 0 : $refs->{candidate} eq $candidates->[0] ? 1 : 2;
    system('git','checkout','-q','--detach',$candidates->[$index]) == 0 or die "candidate checkout";
    $outputs = {};
}
elsif ($visit eq 'testing') {
    $outcome = $refs->{candidate} eq $candidates->[0] ? 'failed' : 'ok';
    $outputs = {candidate=>$refs->{candidate},suite=>$refs->{suite},report=>"test:$outcome"};
}
elsif ($visit eq 'reviewing') {
    $outcome = $refs->{candidate} eq $candidates->[1] ? 'rejected' : 'ok';
    $outputs = {candidate=>$refs->{candidate}, $outcome eq 'rejected'
        ? (findings=>'review:fix edge case') : (verdict=>'approved')};
}
else { die "Unknown visit $visit" }
print encode_json({outcome=>$outcome,refs=>$outputs}),"\n";
EXECUTOR
chmod 0700, $executor or die $!;
my %outcomes = (
    specification => {ok=>'publish_spec'}, writing_tests => {ok=>'record_suite'},
    defining_work => {ok=>'pin_work'}, implementing => {ok=>'submit_candidate'},
    testing => {ok=>'tests_passed',failed=>'tests_failed'},
    reviewing => {ok=>'approve',rejected=>'request_changes'},
);
my %states = map { $_ => {executor=>$executor,outcomes=>$outcomes{$_}} } keys %outcomes;
$states{integrating} = {publish_ref=>'refs/heads/delivered',outcomes=>{integrated=>'record_integration'}};
my $policy = "$tmp/policy.json";
write_file($policy,encode_json({definition=>'delivery',states=>\%states}));
one('workflow','definition','publish','--id','delivery','--expected',0,'--file',$definition);
one('workflow','instance','start','--id','manual','--definition','delivery','--revision',1);

is(servitor('pause')->{paused},1,'dispatch pause persists');
for (1..5) { servitor('step','--policy',$policy) }
is(servitor('action','list','--instance','manual')->{state},'linked','paused controller queues but does not launch');
is(servitor('resume')->{paused},0,'dispatch resumes');

my $db = "$ENV{XDG_STATE_HOME}/recursiveservitorcli/servitor.sqlite3";
sub rewind_receipt {
    my ($action) = @_;
    my ($id,$state) = @$action{qw(id state)};
    my $data = encode_json($action->{data});
    $data =~ s/'/''/g;
    system('sqlite3',$db,"UPDATE actions SET state='$state',data='$data',retry_at=NULL WHERE id='$id';") == 0
        or die "Rewind controller receipt\n";
}
sub cut_publication_receipt {
    my $sqlite = (grep { -x $_ } map { "$_/sqlite3" } split /:/, $ENV{PATH})[0] // die "sqlite3 missing\n";
    mkdir "$tmp/fault-bin" or die $!;
    copy("$FindBin::Bin/servitor-test-sqlite","$tmp/fault-bin/sqlite3") or die $!;
    chmod 0700, "$tmp/fault-bin/sqlite3" or die $!;
    local $ENV{PATH} = "$tmp/fault-bin:$ENV{PATH}";
    local $ENV{SERVITOR_TEST_SQLITE} = $sqlite;
    local $ENV{SERVITOR_TEST_CUT} = 'publication_receipt';
    local $ENV{SERVITOR_TEST_CUT_MARKER} = "$tmp/git-cut";
    open my $fh, '-|', $cli, 'servitor','step','--policy',$policy or die $!;
    my @out = <$fh>;
    close $fh;
    die "Publication cut missed: @out\n" unless ($? & 127) == 9 && -f "$tmp/git-cut";
}
my %cut = map { $_ => 0 } qw(submission_receipt launch_dispatched transition_receipt);
my ($launch,$workflow_receipt,$publication,$retried);
my $deadline = time + 35;
while (time < $deadline) {
    my $before = servitor('status')->{actions}[0];
    if ($before && $before->{state} eq 'prepared' && $before->{data}{publication} && !$retried++) {
        one('workflow','transition','apply','--id','manual','--expected',$before->{sequence},
            '--operation-id','retry','--name','retry_integration','--ref',"candidate=$c",'--ref','failure=transient');
        next;
    }
    if ($before && $before->{state} eq 'publish_requested' && !$publication) {
        cut_publication_receipt();
        $publication = $before->{id};
        isnt(system($cli,'workflow','transition','apply','--id','manual','--expected',$before->{sequence},
            '--operation-id','late-cancel','--name','cancel','--ref','reason=operator'),0,
            'publication reservation survives a crash and fences cancellation');
        is(output('git','rev-parse','refs/heads/delivered'),"$c\n",'Git committed before the controller was killed');
        is(servitor('action','show',$publication)->{state},'publish_requested','publication receipt was not recorded');
        next;
    }
    my $result = servitor('step','--policy',$policy);
    my $event = $result->{event} // '';
    die "$result->{detail}\n" if $event eq 'blocked';
    if (exists $cut{$event} && !$cut{$event}++) {
        $launch = $result->{action} if $event eq 'launch_dispatched';
        $workflow_receipt = $result->{action} if $event eq 'transition_receipt';
        rewind_receipt($before);
    }
    last if $result->{status} && one('workflow','instance','show','--id','manual')->{state} eq 'done';
    sleep .06 if $result->{status};
}
is(one('workflow','instance','show','--id','manual')->{state},'done','repeated step runs delivery through integration');
is(output('git','rev-parse','refs/heads/delivered'),"$c\n",'integrates the tested and reviewed commit');
my @history = cli('workflow','transition','history','--id','manual');
ok(grep($_->{name} eq 'tests_failed',@history),'test failure drove a new attempt');
ok(grep($_->{name} eq 'request_changes',@history),'review rejection recorded findings');
ok(grep($_->{name} eq 'retry_integration',@history),'integration retry reuses evidence for the approved candidate');
my @receipt = grep { $_->{operation_id} eq ($workflow_receipt // '') } @history;
is(scalar @receipt,1,'lost transition receipt revisits the committed operation once');
ok($launch && $publication && $cut{submission_receipt},'exercised queue, launch and publication receipt recovery');
my $launch_info = servitor('action','show',$launch);
my @items = cli('queue','list','--key',$launch_info->{data}{submission_key});
is(scalar @items,1,'submission is unique by handoff key');
open my $log,'<',"$tmp/executions" or die $!;
is(scalar(grep { /^\Q$launch\E$/ } <$log>),1,'recovered launch invokes its executor once');
close $log;
my @evidence = cli('telos','evidence','list','--work-id',$work->{id});
ok(scalar(@evidence) >= 6 && !grep({ !-f $_->{ref} } @evidence),
    'Telos links executor results to the pinned work revision');
my @landings = grep { $_ eq $c } split /\n/,
    output('git','reflog','show','--format=%H','refs/heads/delivered');
is(scalar @landings,1,'reconciling a lost publication receipt does not update the branch twice');
my @events = cli('servitor','event','list');
ok(@events && $events[-1]{cursor} > 0,'durable event stream has a cursor');
is_deeply([cli('servitor','event','list','--after',$events[-1]{cursor})],[],'event cursor excludes consumed events');

one('workflow','instance','start','--id','watch','--definition','delivery','--revision',1);
my $pid = fork() // die $!;
if (!$pid) {
    open STDOUT,'>',"$tmp/watch.log" or _exit(1);
    open STDERR,'>&',\*STDOUT or _exit(1);
    exec $cli,'servitor','run','--interval',1,'--policy',$policy or _exit(1);
}
$deadline = time + 35;
my $state;
while (time < $deadline) {
    $state = one('workflow','instance','show','--id','watch')->{state};
    last if $state eq 'done';
    sleep .2;
}
kill 'TERM',$pid;
waitpid($pid,0);
is($state,'done','foreground run uses the same state machine');
is_deeply(servitor('status')->{actions},[],'inspection shows no active action');

one('workflow','instance','start','--id','cancelled','--definition','delivery','--revision',1);
servitor('pause');
for (1..5) { servitor('step','--policy',$policy) }
my $stale = servitor('action','list','--instance','cancelled');
one('workflow','transition','apply','--id','cancelled','--expected',0,
    '--operation-id','cancel','--name','cancel','--ref','reason=operator');
for (1..3) { servitor('step','--policy',$policy) }
is(servitor('action','show',$stale->{id})->{state},'superseded','cancelled visit supersedes pending dispatch');
is(one('queue','first','--id',$stale->{data}{queue_id})->{state},'failed','superseded queue entry cannot start');

chdir '/' or die $!;
done_testing();
