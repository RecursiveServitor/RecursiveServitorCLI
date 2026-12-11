#!/usr/bin/env perl
use strict;
use warnings;
use Cwd qw(abs_path);
use Digest::SHA qw(sha256_hex);
use Fcntl qw(:flock);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use Test::More;

my $cli = abs_path("$FindBin::Bin/../bin/servitor");
my $dir = tempdir(CLEANUP=>1);
END { chdir '/' }
local $ENV{XDG_STATE_HOME} = "$dir/state";
chdir $dir or die $!;
make_path('.servitor/workflows');

sub put {
    open my $fh,'>:raw',$_[0] or die $!;
    print {$fh} $_[1] or die $!;
    close $fh or die $!;
}
sub rows {
    open my $pipe,'-|',$cli,@_ or die $!;
    my @out = map { decode_json($_) } <$pipe>;
    close $pipe or die "@_ failed\n";
    return @out;
}
sub one { my ($row)=rows(@_); return $row }
sub reject { return system($cli,@_) != 0 }

put('spec.md',"Pinned specification\n");
my $before = one(qw(telos spec publish --title Earlier --body-file spec.md));
my $artifact = {
    version=>1,id=>'copied-review',
    definition=>{initial=>'review',states=>[qw(review done)],terminal=>['done'],transitions=>[
        {name=>'accept',from=>'review',to=>'done',requires=>[]},
        {name=>'note',from=>'review',to=>'done',requires=>['answer']},
    ]},
    policy=>{states=>{review=>{decision=>{prompt=>'Review the exact revision.',subject_ref=>'spec',choices=>[
        {id=>'accept',label=>'Accept',edge=>'accept'},
        {id=>'note',label=>'Leave a note',edge=>'note',text=>'required',text_ref=>'answer'},
    ]}}}},
    subscriptions=>[{id=>'published',event=>'telos.spec.published',version=>1,inputs=>{spec=>'subject'}}],
};
put('.servitor/workflows/copy.json',encode_json($artifact));
my $approval_only = decode_json(encode_json($artifact));
$approval_only->{id}='approved-only';
$approval_only->{subscriptions}[0]{require}=['approval','criteria'];
put('.servitor/workflows/approved.json',encode_json($approval_only));
put('.servitor/workflows.json',encode_json({version=>1,workflows=>{
    copy=>'.servitor/workflows/copy.json',approved=>'.servitor/workflows/approved.json',
}}));
is(one('step')->{status},'idle','activation does not replay historical publications');
my @publish = qw(telos spec publish --title Current --body-file spec.md --operation-id spec-op);
my $spec = one(@publish);
is_deeply(one(@publish),$spec,'publication replay recovers the original spec');
is(scalar rows(qw(telos event list)),2,'publication replay emits one event');

my ($sqlite) = grep { -x $_ } map { "$_/sqlite3" } split /:/,$ENV{PATH};
make_path('cut');
symlink "$FindBin::Bin/servitor-test-sqlite",'cut/sqlite3' or die $!;
{
    local $ENV{PATH} = "$dir/cut:$ENV{PATH}";
    local @ENV{qw(SERVITOR_TEST_SQLITE SERVITOR_TEST_CUT SERVITOR_TEST_CUT_MARKER)} =
        ($sqlite,'subscription_started',"$dir/cut-marker");
    system($cli,'step');
}
ok(-f 'cut-marker','interrupted after instance creation but before the start receipt');
is(scalar rows(qw(workflow instance list)),1,'the instance survived the interruption');
my $started = one('step');
is($started->{event},'subscription_started','a matching event starts the selected workflow');
my $instance = one(qw(workflow instance show --id),$started->{instance});
is($instance->{refs}{spec},"telos:spec:$spec->{id}:1",'event inputs pin the exact revision');
is(scalar rows(qw(workflow instance list)),1,'approval-specific subscriber excludes a direct publication');
my %dispositions = map { $_->{selection}=>$_->{state} } rows(qw(project subscriptions));
is_deeply(\%dispositions,{approved=>'ignored',copy=>'started'},'subscription dispositions are inspectable');

# An edit after admission must leave the already-selected policy pinned.
$artifact->{policy}{states}{review}{decision}{prompt}='A different prompt.';
put('.servitor/workflows/copy.json',encode_json($artifact));
is(one('step')->{event},'decision_requested','a workflow stage exposes its decision');
my $decision = one(qw(workflow decision list --open));
is($decision->{request}{prompt},'Review the exact revision.','the decision uses the pinned policy');
is($decision->{request}{subject},$instance->{refs}{spec},'the request pins its subject');
my $graph = one(qw(telos graph));
my ($node) = grep { ($_->{id}//'') eq $instance->{id} } @{$graph->{nodes}};
is($node->{decision},$decision->{id},'graph marks the requesting workflow');
ok(!$node->{terminal},'a custom decision stage is nonterminal on the graph');
ok(grep($_->{relation} eq 'triggered' && $_->{to} eq $node->{key},@{$graph->{edges}}),'the graph links the publication trigger');
is(one('step')->{status},'idle','operator wait leaves the controller free');
ok(reject(qw(workflow transition apply --id),$instance->{id},qw(--expected 0 --operation-id bypass --name accept)),
    'a declared decision cannot be bypassed with a plain transition');

my %answer = (expected=>0,subject=>$instance->{refs}{spec},choice=>'note',operation_id=>'response',text=>"Exact text\n");
put('response.json',encode_json({%answer,subject=>'different'}));
my @respond = (qw(workflow decision respond --id),$decision->{id},qw(--file response.json));
ok(reject(@respond),'a response for another subject is rejected');
put('response.json',encode_json(\%answer));
my $resolved = one(@respond);
is($resolved->{status},'resolved','decision is resolved atomically with the transition');
is_deeply(one(@respond),$resolved,'identical response replay returns the same receipt');
put('response.json',encode_json({%answer,operation_id=>'competing'}));
ok(reject(@respond),'a competing response cannot advance an ended visit');
is(one(qw(workflow transition history --id),$instance->{id})->{refs}{answer},"Exact text\n",
    'the accepted text is retained in history');
is(scalar rows(qw(workflow decision list --open)),0,'a resolved request stops waiting');
my ($completed_node) = grep { $_->{key} eq $node->{key} } @{one(qw(telos graph))->{nodes}};
ok($completed_node->{terminal},'the graph exposes the terminal state of a custom workflow');
one('step');
is(scalar rows(qw(workflow instance list)),1,'reconciliation does not start a duplicate');

my $publisher = {
    version=>1,id=>'project-publisher',
    definition=>{initial=>'review',states=>[qw(review publish done)],terminal=>['done'],transitions=>[
        {name=>'approve',from=>'review',to=>'publish',requires=>['candidate']},
        {name=>'published',from=>'publish',to=>'done',requires=>[qw(candidate release)]},
    ]},
    policy=>{states=>{
        review=>{decision=>{prompt=>'Publish the brief as supplied?',subject_ref=>'brief',choices=>[
            {id=>'approve',label=>'Publish brief',edge=>'approve',bind_subject=>'candidate'},
        ]}},
        publish=>{effect=>{adapter=>'builtin:telos-publish-spec',target=>'project-spec',inputs=>{title=>'title',body=>'brief'}},
            outcomes=>{published=>'published'}},
    }},
};
put('.servitor/workflows/publish.json',encode_json($publisher));
put('.servitor/workflows.json',encode_json({version=>1,entry_points=>{brief=>'publisher'},workflows=>{
    copy=>'.servitor/workflows/copy.json',publisher=>'.servitor/workflows/publish.json',
}}));
my $brief = {id=>'custom-brief',title=>'Custom draft',brief=>"Content to publish.\n"};
put('brief.json',encode_json($brief));
my @start = qw(project brief --file brief.json);
is(one(@start)->{node},'workflow:custom-brief','project entry point starts a custom publisher');
is(one(@start)->{node},'workflow:custom-brief','brief replay recovers the configured instance');
is(one('step')->{event},'decision_requested','publisher requests operator approval');
my $approval = one(qw(workflow decision list --id custom-brief --open));
put('approval.json',encode_json({expected=>0,subject=>$brief->{brief},choice=>'approve',operation_id=>'approve-brief'}));
one(qw(workflow decision respond --id),$approval->{id},qw(--file approval.json));
for (1..15) {
    last if one(qw(workflow instance show --id custom-brief))->{state} eq 'done';
    my $step = one('step');
    die $step->{detail} if ($step->{event}//'') eq 'blocked';
}
is(one(qw(workflow instance show --id custom-brief))->{state},'done','custom stages publish through the shared effect');
my @events = rows(qw(telos event list));
is(scalar @events,3,'custom workflow publishes an event exactly once');
is($events[-1]{instance},'custom-brief','publication records the producing workflow');
is($events[-1]{approval},$approval->{id},'publication records approval of its exact body');
is(one('step')->{event},'subscription_started','its publication started the selected subscriber');
is(one('step')->{event},'decision_requested','the downstream workflow requests another decision');

put('.servitor/workflows.json',encode_json({version=>1,entry_points=>{brief=>'interview'},workflows=>{
    interview=>'builtin:telos-interview',
}}));
put('brief.json',encode_json({%$brief,id=>'intake',title=>'Bundled intake'}));
one(@start);
one(qw(workflow transition apply --id intake --expected 0 --operation-id ask-once --name ask --ref),'questions=Which scope?');
is(one('step')->{event},'decision_requested','bundled interview uses a workflow decision for its question');
my $question = one(qw(workflow decision list --id intake --open));
put('approval.json',encode_json({expected=>1,choice=>'answer',operation_id=>'answer-once',text=>'The CLI.'}));
one(qw(workflow decision respond --id),$question->{id},qw(--file approval.json));
one(qw(workflow transition apply --id intake --expected 2 --operation-id propose-once --name propose --ref),'draft=Deliver command help.');
is(one('step')->{event},'decision_requested','bundled interview uses the same contract for approval');
my $draft = one(qw(workflow decision list --id intake --open));
is($draft->{request}{preview},'Deliver command help.','approval is presented with the exact draft');
like($draft->{request}{subject},qr/^sha256:/,'approval pins a digest of the draft');
put('approval.json',encode_json({expected=>3,subject=>$draft->{request}{subject},choice=>'approve',operation_id=>'approve-intake'}));
one(qw(workflow decision respond --id),$draft->{id},qw(--file approval.json));
for (1..15) {
    last if one(qw(workflow instance show --id intake))->{state} eq 'published';
    my $step = one('step');
    die $step->{detail} if ($step->{event}//'') eq 'blocked';
}
is(one(qw(workflow instance show --id intake))->{state},'published','bundled intake publishes through the shared effect');

my $catalog = one(qw(project composer));
my ($trigger) = @{$catalog->{triggers}};
my %submission = map { $_=>$trigger->{$_} } qw(selection trigger revision);
one('pause');
my $lock_dir = "$dir/state/servitor/servitor/" . sha256_hex("dir:$dir");
open my $lock, '>>', "$lock_dir/controller.lock" or die $!;
flock($lock, LOCK_EX) or die $!;
my $text = "  Recover the composer draft.\n";
put('composer.json',encode_json({%submission,operation_id=>'interrupted-start',text=>$text}));
my @submit = qw(project composer --file composer.json);
my $prior_count = scalar rows(qw(workflow instance list));
my $queued = one(@submit);
is($queued->{state},'queued','a paused project accepts a submission while the controller lock is held');
is_deeply(one(@submit),$queued,'duplicate submission returns the same queued receipt');
is(scalar rows(qw(workflow instance list)),$prior_count,'acceptance does not create an instance');
close $lock or die $!;

my $workflow_db = "$dir/state/servitor/workflow.sqlite3";
my $servitor_db = "$dir/state/servitor/servitor.sqlite3";
is(system($sqlite,$workflow_db,"CREATE TRIGGER cut_composer_start BEFORE INSERT ON instances BEGIN
    SELECT RAISE(ABORT, 'fixture interruption'); END;"),0,'arm an interruption at the workflow write');
is(one('step')->{event},'composer_start_blocked','controller reports a failed start independently of the accepted request');
is(one(@submit)->{state},'blocked','the accepted receipt remains inspectable after a failed start');
is(scalar rows(qw(workflow instance list)),$prior_count,'no instance exists after the interrupted write');
is(system($sqlite,$workflow_db,'DROP TRIGGER cut_composer_start;'),0,'restore the workflow write');
put('.servitor/workflows.json','{"version":1}');
is(system($sqlite,$servitor_db,"UPDATE workflow_composer_starts SET retry_at=0;"),0,'make the controller retry due');
my $started_composer = one('step');
is($started_composer->{event},'composer_started','step creates the pinned workflow after its selection is removed');
is($started_composer->{instance},$queued->{id},'step uses the acknowledged instance ID');
is(one('status')->{paused},1,'creating the workflow preserves the dispatch pause');
is(scalar rows(qw(action list --instance),$queued->{id}),0,'a paused step creates the instance without dispatching it');
is_deeply(one(@submit),{%$queued,state=>'started'},'retry observes the same receipt after the controller starts the workflow');
is(scalar rows(qw(workflow instance list)),$prior_count+1,'the interrupted operation starts exactly once');
is(one(qw(workflow instance show --id),$queued->{id})->{refs}{brief},$text,'the workflow retains the exact pinned draft');

is(system($sqlite,$servitor_db,"UPDATE workflow_composer_starts SET state='queued';"),0,'simulate losing the completion receipt after workflow creation');
is(one('step')->{instance},$queued->{id},'controller can replay the workflow start');
is(scalar rows(qw(workflow instance list)),$prior_count+1,'replay after workflow creation cannot start a second instance');
done_testing();
