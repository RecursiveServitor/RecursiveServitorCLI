#!/usr/bin/env perl
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use Test::More;
use Time::HiRes qw(sleep);

my $cli = abs_path("$FindBin::Bin/../bin/servitor");
my $dir = tempdir(CLEANUP=>1);
END { chdir '/' }
local $ENV{XDG_STATE_HOME} = "$dir/state";
local $ENV{PATH} = "$dir:$ENV{PATH}";
local $ENV{FIXTURE} = $dir;
chdir $dir or die $!;
make_path('.servitor/providers','.servitor/workflows');

sub put {
    my ($path,$body,$executable) = @_;
    open my $fh,'>:raw',$path or die $!;
    print {$fh} $body or die $!;
    close $fh or die $!;
    chmod 0700,$path or die $! if $executable;
}
sub one {
    open my $pipe,'-|',$cli,@_ or die $!;
    my @out = map { decode_json($_) } <$pipe>;
    close $pipe or die "@_ failed\n";
    return $out[0];
}
sub action { return one(qw(action list --instance),$_[0]) }
sub until_state {
    my ($id,$state) = @_;
    for (1..80) {
        my $a = action($id);
        return $a if $a && $a->{state} eq $state;
        one('step');
        sleep .03;
    }
    die "Never reached $state for $id: " . encode_json(action($id));
}
sub uuid {
    open my $fh,'<','/proc/sys/kernel/random/uuid' or die $!;
    chomp(my $id = <$fh>);
    return $id;
}
sub retry_args {
    my ($a) = @_;
    return (qw(workflow retry --id),$a->{id},'--expected',$a->{sequence},
        '--attempt',$a->{data}{recovery}{id} // $a->{data}{launch_id},'--operation-id',uuid());
}
sub start {
    my ($id,$brief) = @_;
    put('brief',encode_json({id=>$id,title=>$id,brief=>$brief}));
    return one(qw(project brief --file brief));
}
sub config {
    my ($selection,$provider) = @_;
    put('.servitor/workflows.json',encode_json({version=>1,
        entry_points=>{brief=>$selection},recovery=>{provider=>$provider},
        workflows=>{original=>'.servitor/workflows/original.json',copy=>'.servitor/workflows/copy.json',
            safe=>'.servitor/workflows/safe.json'}}));
}

put('at',<<'AT',1);
#!/bin/sh
set -eu
file=$(mktemp)
cat > "$file"
sh "$file" >&2 || :
rm -f -- "$file"
echo 'job 1 at now' >&2
AT
put('.servitor/providers/stage',<<'STAGE',1);
#!/bin/sh
set -eu
prompt=$(cat)
case "$prompt" in
  *SAFE_MARKER*)
    if [ ! -e "$FIXTURE/safe-ready" ]; then exit 2; fi
    printf '%s\n' '{"outcome":"ok","refs":{"report":"Safe retry"}}' > "$SERVITOR_RESULT_FILE"
    ;;
  *)
    printf '%s\n' 'Applied exactly once' >> "$FIXTURE/work-done"
    printf '%s\n' 'Invalid structured output' > "$SERVITOR_RESULT_FILE"
    ;;
esac
STAGE
put('.servitor/providers/investigator',<<'INVESTIGATOR',1);
#!/bin/sh
set -eu
test "$SERVITOR_RECOVERY" = 1
"$SERVITOR_PROGRESS" "Checking the retained evidence"
prompt=$(cat)
case "$prompt" in
  *FORENSIC_MARKER*Invalid*|*Invalid*FORENSIC_MARKER*) ;;
  *) exit 2 ;;
esac
printf '%s\n' "$SERVITOR_RUN_ID" >> "$FIXTURE/investigations"
case "$prompt" in
  *operator-confirmed*) ;;
  *ASK_FOR_EVIDENCE*)
    printf '%s\n' '{"outcome":"decision","refs":{"report":"Need independent evidence","question":"Did you see the durable marker?"}}' > "$SERVITOR_RESULT_FILE"
    exit 0 ;;
esac
printf '%s\n' '{"outcome":"completed","refs":{"report":"Found the durable marker","result":"{\"outcome\":\"ok\",\"refs\":{\"report\":\"Recovered\"}}"}}' > "$SERVITOR_RESULT_FILE"
INVESTIGATOR
put('verify',<<'VERIFY',1);
#!/usr/bin/env perl
use JSON::PP;
die unless $ARGV[0] eq 'verify' && -s 'work-done';
my $input=decode_json(do { local $/; <STDIN> });
my $result=decode_json($input->{finding}{refs}{result});
print encode_json({verified=>'completed',result=>$result}),"\n";
VERIFY
my $artifact = {
    version=>1,id=>'recovery-original',
    definition=>{initial=>'working',states=>[qw(working done)],terminal=>['done'],transitions=>[
        {name=>'finish',from=>'working',to=>'done',requires=>['report']},
    ]},
    policy=>{states=>{working=>{provider=>'stage',outcomes=>{ok=>'finish'},recovery=>{
        instructions=>'FORENSIC_MARKER. Confirm the marker.',verify=>"$dir/verify",
    }}}},
};
put('.servitor/workflows/original.json',encode_json($artifact));
$artifact->{id}='recovery-renamed';
put('.servitor/workflows/copy.json',encode_json($artifact));
$artifact->{id}='retry-safe';
$artifact->{policy}{states}{working}{recovery}={read_only=>JSON::PP::true};
put('.servitor/workflows/safe.json',encode_json($artifact));

config('safe','investigator');
start('safe-node','SAFE_MARKER');
my $fail = until_state('safe-node','failed');
my $node = one(qw(telos graph --node workflow:safe-node));
ok($node->{retry}{available},'the failed workflow exposes the common Retry action');
my @retry = retry_args($fail);
my $receipt = one(@retry);
is($receipt->{action},$fail->{id},'retry keeps the logical node');
isnt($receipt->{attempt},$fail->{data}{launch_id},'retry reserves a new attempt');
is_deeply(one(@retry),$receipt,'lost acknowledgement replays the original retry receipt');
my @competing = @retry;
$competing[-1] = uuid();
ok(system($cli,@competing) != 0,'competing request cannot launch another attempt');
put('safe-ready','');
my $done = until_state('safe-node','applied');
is($done->{data}{refs}{brief},'SAFE_MARKER','retry preserves pinned inputs');
is(scalar @{$done->{data}{previous_attempts}},1,'retry retains the previous failure');

for my $selection (qw(original copy)) {
    config($selection,'missing-investigator');
    start($selection,'Write once and retain the evidence.');
    my $blocked = until_state($selection,'recovery_blocked');
    like($blocked->{blocker},qr/missing-investigator/,'missing recovery provider is actionable');
    config($selection,'investigator');
    my $queued = one(retry_args($blocked));
    is($queued->{state},'recovery_queued','Retry dispatches an investigator for the unclear outcome');
    config($selection,'future-investigator');
    my $applied = until_state($selection,'applied');
    is($applied->{data}{recovery}{provider},'investigator','queued recovery pins the configured provider');
    is($applied->{data}{provider},'stage','original execution provider is independent');
    is($applied->{data}{result}{refs}{report},'Recovered','verified recovery finishes the original visit');
    my $recovery_run = $applied->{data}{recovery}{id};
    my $progress = one(qw(run progress),$recovery_run);
    is($progress->{events}[0]{text},'Checking the retained evidence','recovery output is readable from the owning project');
    my $canvas = one(qw(telos graph));
    ok(scalar(grep { $_->{from} eq "action:$applied->{id}" && $_->{to} eq "run:$recovery_run" }
        @{$canvas->{edges}}),'the graph links the recovery execution to the visit');
}
config('original','investigator');
start('needs-operator','ASK_FOR_EVIDENCE');
my $waiting = until_state('needs-operator','recovery_decision');
my $decision = one(qw(workflow decision list --id needs-operator --open));
is($decision->{id},$waiting->{data}{recovery}{decision},'recovery uses the common decision reader');
is($decision->{request}{prompt},'Did you see the durable marker?','the recovery question reaches the operator');
my $graph = one(qw(telos graph --node workflow:needs-operator));
is($graph->{operator_decision}{id},$decision->{id},'the owning workflow node carries the decision');
put('answer',encode_json({expected=>$decision->{visit},subject=>$decision->{request}{subject},
    choice=>'evidence',text=>'operator-confirmed',operation_id=>uuid()}));
my @respond = (qw(workflow decision respond --id),$decision->{id},'--file','answer');
my $response = one(@respond);
is($response->{sequence},$decision->{visit},'recording evidence does not advance the original visit');
is_deeply(one(@respond),$response,'evidence response is replayable');
my $resolved = until_state('needs-operator','applied');
is($resolved->{data}{recovery}{operator_evidence}{text},'operator-confirmed','a new investigation receives the response');

open my $writes,'<','work-done' or die $!;
is(scalar(<$writes> =~ /Applied exactly once/),1,'the operation left durable evidence');
my @writes = <$writes>;
is(1+@writes,3,'each workflow ran its original effect once');
open my $runs,'<','investigations' or die $!;
my @runs = <$runs>;
is(scalar @runs,4,'each outcome dispatched one investigator plus the requested follow-up');

put('effect',<<'EFFECT',1);
#!/usr/bin/env perl
use JSON::PP;
my $intent=decode_json(do { local $/; <STDIN> });
my $state = -f 'effect-destination' ? 'present' : 'absent';
if ($ARGV[0] eq 'apply') {
    open my $fh,'>>','effect-destination' or die $!;
    print {$fh} "$intent->{operation_id}\n";
    close $fh or die $!;
    $state='unknown';
}
print encode_json({state=>$state,target=>$intent->{target},candidate=>$intent->{candidate},release=>'dest:1'}),"\n";
EFFECT
put('.servitor/providers/effect-inspector',<<'INSPECT',1);
#!/bin/sh
set -eu
prompt=$(cat)
case "$prompt" in *effect-destination*) ;; *) exit 2 ;; esac
printf '%s\n' '{"outcome":"unknown","refs":{"report":"Recheck the destination receipt."}}' > "$SERVITOR_RESULT_FILE"
INSPECT
my $effect_artifact = {
    version=>1,id=>'external-effect-copy',
    definition=>{initial=>'review',states=>[qw(review publish done)],terminal=>['done'],transitions=>[
        {name=>'approve',from=>'review',to=>'publish',requires=>['candidate']},
        {name=>'finish',from=>'publish',to=>'done',requires=>[qw(candidate release)]},
    ]},
    policy=>{states=>{
        review=>{decision=>{prompt=>'Apply the effect?',subject_ref=>'brief',choices=>[
            {id=>'approve',label=>'Approve',edge=>'approve',bind_subject=>'candidate'},
        ]}},
        publish=>{effect=>{adapter=>"$dir/effect",target=>'effect-destination'},outcomes=>{published=>'finish'}},
    }},
};
put('.servitor/workflows/effect.json',encode_json($effect_artifact));
put('.servitor/workflows.json',encode_json({version=>1,entry_points=>{brief=>'effect'},
    workflows=>{effect=>'.servitor/workflows/effect.json'},recovery=>{provider=>'effect-inspector'}}));
start('effect-node','Exact effect subject');
one('step');
my $approval = one(qw(workflow decision list --id effect-node --open));
put('approve',encode_json({expected=>$approval->{visit},subject=>$approval->{request}{subject},
    choice=>'approve',operation_id=>uuid()}));
one(qw(workflow decision respond --id),$approval->{id},'--file','approve');
my $landed = until_state('effect-node','applied');
is($landed->{data}{recovery}{provider},'effect-inspector','effect uncertainty dispatched project recovery');
is($landed->{data}{result}{refs}{release},'dest:1','the effect adapter verified the receipt after investigation');
open my $destination,'<','effect-destination' or die $!;
chomp(my @applies = <$destination>);
is_deeply(\@applies,[$landed->{data}{effect}{operation_id}],'receipt recovery never reapplies the effect');

done_testing();
