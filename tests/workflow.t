#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use POSIX qw(_exit);

my $cli = "$FindBin::Bin/../bin/recursive-servitor";
my $definition = "$FindBin::Bin/../docs/delivery-workflow.json";
my $tmp = tempdir(CLEANUP => 1);
local $ENV{XDG_STATE_HOME} = "$tmp/state";

sub rows {
    open my $fh, '-|', $cli, @_ or die $!;
    my @out = map { decode_json($_) } <$fh>;
    close $fh or die "recursive-servitor @_ failed";
    return @out;
}
sub wf { my ($row) = rows('workflow', @_); return $row; }
sub queue { my ($row) = rows('queue', @_); return $row; }
sub attempt {
    my ($output, @args) = @_;
    my $pid = fork() // die $!;
    if (!$pid) {
        open STDERR, '>', "$output.err" or _exit(1);
        open STDOUT, '>', $output or _exit(1);
        exec $cli, @args or _exit(1);
    }
    return $pid;
}
sub rejected {
    my $pid = attempt("$tmp/rejected", @_);
    waitpid($pid, 0);
    return $? >> 8;
}
sub git_ok { system('git', @_) == 0 or die "git @_\n"; }
sub step {
    my ($seq, $edge, @refs) = @_;
    return ('transition','apply','--id','delivery-1','--expected',$seq,'--operation-id',"op-$seq",
            '--name',$edge,map { ('--ref',$_) } @refs);
}

git_ok('init','-q',"$tmp/main");
chdir "$tmp/main" or die $!;
git_ok('-c','user.name=Test','-c','user.email=test@example.org','commit','-qm','base','--allow-empty');
git_ok('worktree','add','-q','--detach',"$tmp/tree");
git_ok('clone','-q','.',"$tmp/clone");

my @publish = ('definition','publish','--id','delivery','--file',$definition);
my $v1 = wf(@publish,'--expected',0);
is($v1->{revision},1,'definition published with normalized records');
is_deeply(wf('definition','show','--id','delivery'),$v1,'definition round trips');
my @start = ('instance','start','--id','delivery-1','--definition','delivery','--revision',1,
    '--ref','request=42');
my $started = wf(@start);
is($started->{state},'specification','instance begins at defined state');
is(wf(@publish,'--expected',1)->{revision}, 2, 'new definition revision published');
is(wf('instance','show','--id','delivery-1')->{revision},1,'active instance remains pinned');
ok(rejected('workflow',@publish,'--expected',1),'stale definition publication rejected');
is(wf('definition','show','--id','delivery','--revision',1)->{revision},1,'old definition remains available');

my $spec = wf(step(0,'publish_spec','spec=spec:1'));
is_deeply(wf(@start),$started,'start replay returns historical receipt');
ok(rejected('workflow',@start,'--ref','extra=fact'),'start ID cannot be rebound');
wf(step(1,'record_suite','suite=suite:v1'));
wf(step(2,'pin_work','work=telos:work:pinned','suite=suite:v1'));
my @available = rows('workflow','transition','list','--id','delivery-1');
is_deeply([map {$_->{name}} @available],[qw(cancel submit_candidate worker_failed)],'available branches listed');
ok(rejected('workflow',step(3,'worker_failed')),'outcome requires failure evidence');
is(wf(step(3,'worker_failed','failure=build.log'))->{destination},'blocked','worker failure branch');
wf(step(4,'retry_work','resolution=retry-approved'));

my $legacy = queue('submit','--ref','legacy','--provider','test');
my $queue_db = "$ENV{XDG_STATE_HOME}/recursiveservitorcli/queue.sqlite3";
system('sqlite3',$queue_db,'DROP TABLE queue_submissions;') == 0 or die 'prepare legacy schema';
is(queue('first','--id',$legacy->{id})->{ref},'legacy','queue migration preserves existing items');
my $dependency = queue('claim','--id',$legacy->{id});
queue('complete','--id',$legacy->{id},'--token',$dependency->{token},'--result','available');

my @handoff = ('handoff','register','--id','delivery-1','--sequence',5,'--name','implement',
    '--ref','telos:work:pinned','--provider','worker','--tag','linux','--tag',"\xC3\xA6",
    '--after',$legacy->{id});
my $handoff = wf(@handoff);
my $key = $handoff->{submission_key};
is(wf(@handoff)->{submission_key},$key,'handoff replay returns stable submission key');
ok(rejected('workflow',@handoff,'--tag','changed'),'handoff inputs cannot be changed');
is(wf('handoff','list','--unlinked')->{name},'implement','missing receipts discoverable');

my @enqueue = ('queue','submit','--key',$key,'--ref','telos:work:pinned','--provider','worker',
    '--tag',"\xC3\xA6",'--tag','linux','--tag','linux','--after',$legacy->{id},'--after',$legacy->{id});
my @pids = map { attempt("$tmp/receipt$_", @enqueue) } 1..4;
my @status;
for (@pids) { waitpid($_,0); push @status,$? >> 8 }
is_deeply(\@status,[(0)x4],'concurrent submissions all receive a receipt');
my @receipts;
for (1..4) {
    open my $fh, '<', "$tmp/receipt$_" or die $!;
    push @receipts, decode_json(<$fh>)->{id};
}
is_deeply(\@receipts,[($receipts[0])x4],'concurrent retries allocate one queue item');
my $qid = $receipts[0];
is(queue('first','--key',$key)->{id},$qid,'recover item from submission key');
ok(rejected('queue',@enqueue,'--tag','changed'),'same key with different inputs conflicts');
ok(rejected('queue','submit','--key',$key,'--ref','telos:work:pinned','--provider','worker',
    '--tag',"\xC3\xA6",'--tag','linux'),'same key with different prerequisites conflicts');

chdir "$tmp/tree" or die $!;
is(wf('instance','show','--id','delivery-1')->{sequence},5,'linked worktree shares instance');
my $candidate = wf(step(5,'submit_candidate','candidate=abc'));
is($candidate->{destination},'testing','worker completed branch');
my $receipt = wf('handoff','attach','--key',$key,'--queue-id',$qid);
is($receipt->{current_sequence},6,'historical receipt can attach and exposes stale visit');
is($receipt->{queue_id},$qid,'receipt links original queue item');
is(wf('handoff','attach','--key',$key,'--queue-id',$qid)->{queue_id},$qid,'attachment replay succeeds');
ok(rejected('workflow','handoff','attach','--key',$key,'--queue-id',$legacy->{id}),'wrong receipt rejected');
ok(rejected('workflow',@handoff,'--name','another'),'new handoff for old visit rejected');
is(wf('handoff','show','--key',$key)->{sequence},5,'queue key resolves exact visit');

wf(step(6,'tests_failed','candidate=abc','suite=suite:v1','report=report:failed'));
wf(step(7,'submit_candidate','candidate=def'));
ok(rejected('workflow','transition','apply','--id','delivery-1','--expected',6,
    '--operation-id','delayed','--name','tests_passed','--ref','candidate=abc','--ref','suite=suite:v1',
    '--ref','report=late'),'stale result cannot advance another visit to the same state');
wf(step(8,'tests_passed','candidate=def','suite=suite:v1','report=report:pass'));
my @review = step(9,'request_changes','candidate=def',"findings=report:a=b\nline");
my $review = wf(@review);
is($review->{destination},'implementing','review rejection returns to implementation');
is($review->{refs}{findings},"report:a=b\nline",'findings available for next executor');
wf(step(10,'submit_candidate','candidate=ghi'));
is_deeply(wf(@review),$review,'transition replay returns original receipt after state advances');
ok(rejected('workflow',step(9,'request_changes','candidate=def','findings=other')),'changed operation replay conflicts');
wf(step(11,'tests_passed','candidate=ghi','suite=suite:v1','report=report:pass2'));
is(wf(step(12,'approve','candidate=ghi','verdict=approved'))->{destination},'integrating','review approval branches to integration');
wf(step(13,'retry_integration','candidate=ghi','failure=branch-lock'));
wf(step(14,'retest_candidate','candidate=jkl','integration_record=merge-preparation'));
wf(step(15,'tests_passed','candidate=jkl','suite=suite:v1','report=report:pass3'));
wf(step(16,'approve','candidate=jkl','verdict=approved2'));
wf(step(17,'record_integration','candidate=jkl','integrated_commit=jkl','verification=checks'));
is(wf('instance','show','--id','delivery-1')->{state},'done','integration reaches terminal state');
is(scalar(rows('workflow','transition','history','--id','delivery-1')),18,'one history row per committed transition');
is_deeply([rows('workflow','instance','list','--active')],[],'active listing omits finished work');
ok(rejected('workflow','handoff','register','--id','delivery-1','--sequence',18,'--name','extra',
    '--ref','work','--provider','worker'),'terminal instance cannot register new work');

my $claimed = queue('claim','--key',$key);
queue('complete','--id',$qid,'--token',$claimed->{token},'--result','finished');
is(queue(@enqueue[1..$#enqueue])->{id}, $qid, 'key replay after completion returns original item');

chdir "$tmp/clone" or die $!;
is_deeply([rows('workflow','instance','list')],[],'separate clones have isolated instances');
ok(rejected('workflow','handoff','show','--key',$key),'separate clone cannot resolve handoff');
my ($verb, @submission) = @enqueue[1..$#enqueue];
my @isolated;
while (@submission) {
    my ($flag,$arg) = splice @submission,0,2;
    push @isolated,$flag,$arg unless $flag eq '--after';
}
isnt(queue($verb,@isolated)->{id},$qid,'same queue key can be used in a separate clone');

chdir "$tmp/main" or die $!;
wf('instance','start','--id','race','--definition','delivery','--revision',2);
my @race = (
    attempt("$tmp/advance",'workflow','transition','apply','--id','race','--expected',0,
        '--operation-id','advance','--name','publish_spec','--ref','spec=spec:2'),
    attempt("$tmp/cancel",'workflow','transition','apply','--id','race','--expected',0,
        '--operation-id','cancel','--name','cancel','--ref','reason=operator'),
);
my @race_status;
for (@race) { waitpid($_,0); push @race_status,$? >> 8 }
is(scalar(grep { $_ == 0 } @race_status),1,'one of two competing transitions advances the visit');
is(scalar(rows('workflow','transition','history','--id','race')),1,'losing branch leaves no transition history');

my @parent = qw(instance start --id parent --definition delivery --revision 1);
wf(@parent);
my @child = qw(child start --id parent --expected 0 --definition delivery --revision 1 --until cancelled);
wf(@child,'--child','first','--ref','work=a');
wf(@child,'--child','first','--ref','work=a');
ok(rejected('workflow',@child,'--child','first','--ref','work=b'),'child retry cannot rebind inputs');
wf(@child,'--child','second','--require','candidate=revision');
ok(rejected('workflow',@child,'--child','second','--require','candidate=different'),'replay preserves result condition');
my @join = qw(child join --id parent --expected 0 --child first --child second --operation-id joined --name publish_spec --ref spec=example);
ok(rejected('workflow',@join),'incomplete children cannot advance parent');
ok(rejected('workflow',qw(child start --id parent --expected 0 --child first --definition delivery --revision 2 --until done)),
    'existing child cannot be rebound to a different definition');
for my $child (qw(first second)) {
    wf(qw(transition apply --id),$child,qw(--expected 0 --operation-id finish --name cancel --ref reason=example --ref candidate=revision));
}
ok(rejected('workflow',qw(child join --id parent --expected 0 --child first --operation-id partial --name publish_spec --ref spec=example)),
    'partial join cannot silently omit a registered sibling');
my $joined = wf(@join);
my $outcomes = decode_json($joined->{refs}{children});
is_deeply([sort keys %$outcomes],[qw(first second)],'join receipt preserves all requested children');
is($outcomes->{second}{refs}{candidate},'revision','join preserves terminal subject');
is_deeply(wf(@join),$joined,'lost join receipt replays exactly');
is(wf(qw(child list --id parent --expected 0))->{join_operation},'joined','child request names the consuming parent operation');
ok(rejected('workflow',qw(transition apply --id parent --expected 0 --operation-id answer --name cancel --ref reason=late)),
    'answer for a closed round is rejected');
wf(qw(child start --id parent --expected 1 --child unfinished --definition delivery --revision 1 --until cancelled --require reason=accepted));
wf(qw(transition apply --id unfinished --expected 0 --operation-id failure --name cancel --ref reason=failed));
is(wf(qw(child list --id parent --expected 1))->{disposition},'failed','terminal state with wrong result is inspectable as failed');
wf(qw(child start --id parent --expected 1 --child independent --definition delivery --revision 1 --until done));
wf(qw(transition apply --id parent --expected 1 --operation-id supersede --name cancel --ref reason=operator));
my @closed=rows(qw(workflow child list --id parent --expected 1));
is_deeply([map {$_->{disposition}} @closed],[('closed_visit') x 2],'supersession detaches failed and still-running children');
ok(rejected('workflow',qw(child start --id parent --expected 1 --child late --definition delivery --revision 1 --until done)),
    'a closed visit cannot register additional children');

chdir '/' or die $!;
done_testing();
