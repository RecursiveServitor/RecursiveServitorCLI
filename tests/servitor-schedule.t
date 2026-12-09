#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use CodexResult;
use File::Temp qw(tempdir);
use JSON::PP;
use Test::More;

my $cli = "$FindBin::Bin/../bin/recursive-servitor";
my $tmp = tempdir(CLEANUP=>1);
chdir $tmp or die $!;
system(qw(git init -q)) == 0 or die;
system(qw(git -c user.name=test -c user.email=test@localhost commit -qm base --allow-empty)) == 0 or die;
local $ENV{PATH} = "$tmp:$ENV{PATH}";
local $ENV{XDG_STATE_HOME} = "$tmp/state";
sub put { open my $f,'>',$_[0] or die $!; print {$f} $_[1]; close $f or die $! }
sub rows {
    open my $f,'-|',$cli,@_ or die $!;
    my @rows = map { decode_json($_) } <$f>;
    close $f or die "@_ failed\n";
    return @rows;
}
sub one { my ($row) = rows(@_); return $row }
system('git','init','-q','--bare',"$tmp/upstream.git") == 0 or die;
system('git','remote','add','upstream',"$tmp/upstream.git") == 0 or die;
mkdir '.recursive-servitor' or die $!;
put('.recursive-servitor/workspace.json',encode_json({provider=>'git',options=>{remote=>'upstream'}}));
put('at', "#!/bin/sh\nexec /bin/sh\n");
put('codex', <<'MOCK');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
local $/;
my $input = <STDIN>;
my ($line) = $input =~ /^(\{"contracts".*\})$/m;
my $r = decode_json($line);
my $id = '003399ac-7682-46ac-b442-60e94efd549c';
die "scheduled provider ran outside the task workspace" unless -f '.git' && $r->{task} eq $r->{work}{id};
if (!$r->{sequence}) {
    open my $draft,'>','uncommitted-draft' or die $!;
    print {$draft} "original draft\n";
    close $draft;
} else {
    die "lost on-disk work during handoff" unless -s 'uncommitted-draft';
}
my $resume = grep { $_ eq 'resume' } @ARGV;
die "missing or unexpected resume" if !!$resume != ($r->{sequence} == 2);
if ($resume) {
    open my $draft,'>','uncommitted-draft' or die $!;
    print {$draft} "revised draft\n";
    close $draft;
}
my $result = $r->{visit} eq 'review' ? {outcome=>'reject',refs=>{candidate=>$r->{refs}{candidate},findings=>'review-42'}}
    : $resume ? {outcome=>'done',refs=>{}}
    : {outcome=>'ready',refs=>{}};
die "missing rework context" if $resume && ($r->{refs}{findings} ne 'review-42' || $r->{work}{instructions} !~ /original task/);
my ($schema_path) = map { $ARGV[$_+1] } grep { $ARGV[$_] eq '--output-schema' } 0..$#ARGV;
open my $schema,'<',$schema_path or die "missing output schema";
my $branches = decode_json(<$schema>)->{properties}{result}{anyOf};
my %branches = map { %{$_->{properties}} } @$branches;
die "wrong allowed outcomes" unless join(',',sort keys %branches) eq join(',',sort keys %{$r->{outcomes}});
for my $outcome (keys %branches) {
    my $edge = $r->{outcomes}{$outcome};
    my $required = defined $edge ? $r->{contracts}{$edge} : [];
    my $refs = $branches{$outcome}{properties}{refs};
    die "schema disagrees with resolved contract" unless join(',',sort @$required) eq join(',',sort @{$refs->{required}});
}
die "worker asked for controller-issued candidate" if $r->{visit} eq 'worker' && @{$branches{ready}{properties}{refs}{required}};
my ($path) = map { $ARGV[$_+1] } grep { $ARGV[$_] eq '--output-last-message' } 0..$#ARGV;
open my $out,'>',$path or die $!;
print {$out} encode_json({result=>{$result->{outcome}=>{refs=>$result->{refs},extra_refs=>[{key=>'note',value=>'additional evidence'}]}}});
close $out or die $!;
print encode_json({type=>'thread.started',thread_id=>$id}),"\n";
MOCK
chmod 0700, 'at','codex' or die $!;
put('md','original task');
my $spec = one(qw(telos spec publish --title Task --body-file md));
my $work = one(qw(telos work create --spec-id),$spec->{id},qw(--spec-revision 1 --instructions-file md --criteria-file md));
put('def',encode_json({initial=>'worker',states=>[qw(worker review done)],terminal=>['done'],transitions=>[
    {from=>'worker',name=>'submit',to=>'review',requires=>['candidate']},
    {from=>'review',name=>'reject',to=>'worker',requires=>[qw(findings candidate)]},
    {from=>'worker',name=>'finish',to=>'done',requires=>[]}]}));
one(qw(workflow definition publish --id flow --expected 0 --file def));
my $dependency = one(qw(queue submit --ref input --provider other));
put('policy',encode_json({definition=>'flow',states=>{
    worker=>{provider=>'codex',candidate_transition=>'submit',tags=>['implementation'],prerequisites=>[$dependency->{id}],outcomes=>{ready=>'submit',done=>'finish',hold=>undef}},
    review=>{provider=>'codex',outcomes=>{reject=>'reject'}}}}));
sub start { one(qw(workflow instance start --id),$_[0],qw(--definition flow --revision 1 --ref),"work=$_[1]") }
start('a-broken','invalid-work-reference');
start('b-delivery',$work->{ref});
sub step { one(qw(servitor step --policy policy)) }
is(step()->{state},'preparation_blocked','bad reference has its own durable blocker');
for (1..5) {step()}
my ($first) = rows(qw(servitor action list --instance b-delivery));
is($first->{state},'linked','independent visit waits for its prerequisite');
my $item = one(qw(queue first --id),$first->{data}{queue_id});
is_deeply($item->{tags},['implementation'],'handoff preserves tags');
my $claim = one(qw(queue claim --id),$dependency->{id});
one(qw(queue complete --id),$dependency->{id},'--token',$claim->{token},qw(--result ready));
for (1..65) {
    step();
    last if one(qw(workflow instance show --id b-delivery))->{state} eq 'done';
}
my @actions = sort { $a->{sequence} <=> $b->{sequence} } rows(qw(servitor action list --instance b-delivery));
is_deeply([map { $_->{state} } @actions],[('applied') x 3],'provider results drive the review loop');
my ($original,$review,$rework) = map { $_->{data} } @actions;
is($review->{result}{refs}{note},'additional evidence','provider extras survive normalization');
my $candidate = $original->{result}{refs}{candidate};
is($candidate,$original->{workspace_revision},'submission takes candidate from the checkpoint receipt');
ok($candidate ne $rework->{workspace_revision},'later edits produce a distinct checkpoint');
is(qx(git show $candidate:uncommitted-draft),"original draft\n",'reviewed revision retains the submitted file');
is(qx(git --git-dir="$tmp/upstream.git" for-each-ref --format='%(objectname)' refs/tags/rscli/candidates),"$candidate\n",
    'project provider configuration syncs the immutable submission');
my $queue = one(qw(queue first --id),$original->{queue_id});
open my $evidence,'<',$queue->{result} or die $!;
is(decode_json(scalar <$evidence>)->{refs}{candidate},$candidate,'queue result includes controller-issued candidate');
close $evidence;
is($rework->{source_attempt},$original->{attempt_id},'rework selects the candidate-producing worker');
my $attempt = one('run','sessions',$rework->{run_id});
is($attempt->{session_mode},'resumed','scheduler reports confirmed provider resumption');
is(one('run','show',$rework->{run_id})->{attempt_id},$attempt->{attempt_id},'durable result identifies its producing attempt');
start('c-cancel',$work->{ref});
my $action;
for (1..12) {
    step();
    ($action) = rows(qw(servitor action list --instance c-cancel));
    last if $action && $action->{state} eq 'launch_requested';
}
one(qw(workflow transition apply --id c-cancel --expected 0 --operation-id external --name finish));
for (1..5) { step() }
my ($closed) = grep { $_->{id} eq $action->{id} } rows(qw(telos execution list --work-id),$work->{id});
is($closed->{status},'cancelled','superseded launch closes its Telos execution');
chdir '/' or die $!;
for my $case (
    ['missing required ref', {refs=>{},extra_refs=>[]}],
    ['extra shadows required ref', {refs=>{candidate=>'a'},extra_refs=>[{key=>'candidate',value=>'b'}]}],
    ['duplicate extra ref', {refs=>{candidate=>'a'},extra_refs=>[({key=>'reason',value=>'b'}) x 2]}],
) {
    my ($label,$fields) = @$case;
    ok(!eval { CodexResult::decode_result({done=>['candidate']},{result=>{done=>$fields}}) }, $label);
}
done_testing();
