#!/usr/bin/env perl
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use Test::More;
use Time::HiRes qw(time sleep);
use lib "$FindBin::Bin/../lib";
use Actualization ();
use StateDB ();
use Runs ();

my $cli=abs_path("$FindBin::Bin/../bin/servitor");
my $dir=tempdir(CLEANUP=>1);
END { chdir '/' }
local $ENV{XDG_STATE_HOME}="$dir/state";
local $ENV{PATH}="$dir:$ENV{PATH}";
local $ENV{ACTUALIZATION_FIXTURE}=$dir;
mkdir "$dir/repo" or die $!;
chdir "$dir/repo" or die $!;
sub put { open my $f,'>:raw',$_[0] or die $!; print {$f} $_[1]; close $f or die $! }
sub run {
    open my $f,'-|',@_ or die $!;
    my @out = <$f>;
    close $f or die "@_ failed\n";
    return @out;
}
sub rows { map { decode_json($_) } run($cli,@_) }
sub one { my ($r)=rows(@_); $r }
sub git { chomp(my @out=run('git',@_)); join "\n", @out }
git(qw(init -q));
git(qw(config user.name Fixture));
git(qw(config user.email fixture@example.test));
git(qw(commit -qm base --allow-empty));
git(qw(branch delivery));
my $base=git(qw(rev-parse HEAD));
put("$dir/spec","Produce Alpha, Beta and a consumer of Alpha.\n");
my $spec=one(qw(telos spec publish --title Pilot --body-file),"$dir/spec");
my @ob=(qw(telos obligation),);
my @subject=('--spec-id',$spec->{id},'--revision',1);
one(@ob,'define',@subject,qw(--id example --scope repository --criterion),'Delivery contains Alpha, Beta and the Alpha consumer.');
is(one(@ob,'list',@subject,'--source',$base)->{reason},'missing_evidence','untested obligation is unknown');
one(@ob,'assess',@subject,'--source',$base,qw(--id example --status unsatisfied --evidence fixture:missing --operation-id observed));
is(one(@ob,'list',@subject,'--source',$base)->{status},'unsatisfied','negative evidence creates a gap');
put("$dir/at",<<'AT');
#!/bin/sh
set -eu
file=$(mktemp "$ACTUALIZATION_FIXTURE/at.XXXXXXXX")
cat > "$file"
(sh "$file"; rm -f "$file") </dev/null >>"$ACTUALIZATION_FIXTURE/scheduled.log" 2>&1 &
echo "job $$ at now" >&2
AT
put("$dir/codex",<<'MOCK');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
use Time::HiRes qw(sleep);
local $/;
my $input=<STDIN>;
my ($line)=$input =~ /^(\{"contracts".*\})$/m;
my $req=decode_json($line);
my ($path)=map { $ARGV[$_+1] } grep { $ARGV[$_] eq '--output-last-message' } 0..$#ARGV;
my ($visit,$refs,$work)=@$req{qw(visit refs work)};
my $result={};
if ($visit eq 'planning') {
    my $gaps=decode_json($refs->{gaps});
    die "Gap missing" unless @$gaps == 1 && $gaps->[0]{obligation} eq 'example';
    my $plan={ version=>1, dispositions=>[], items=>[map {
        {id=>$_, mode=>'implement', instructions=>$_, criteria=>"Verify $_",
         priority=>1, obligations=>['example'], requires=>($_ eq 'gamma' ? ['alpha'] : []), resources=>[]}
    } qw(alpha beta gamma)] };
    $result->{plan}=encode_json($plan);
} elsif ($visit eq 'implementing') {
    my $kind=$work->{instructions};
    my $dir=$ENV{ACTUALIZATION_FIXTURE};
    open my $marker,'>',"$dir/started-$kind" or die $!;
    close $marker or die $!;
    if ($kind eq 'alpha' && -f "$dir/retried-alpha") {
        open my $checkpoint,'<','alpha.txt' or die "Lost the previous attempt's checkpoint";
        die "Checkpoint content changed" unless <$checkpoint> eq "alpha\n";
    }
    if ($kind eq 'alpha' || $kind eq 'beta') {
        my $other=$kind eq 'alpha' ? 'beta' : 'alpha';
        for (1..200) { last if -f "$dir/started-$other"; sleep .05 }
        die "Independent work did not overlap" unless -f "$dir/started-$other";
    }
    die "Dependent work lacks Alpha" if $kind eq 'gamma' && !-f 'alpha.txt';
    open my $file,'>',"$kind.txt" or die $!;
    print {$file} "$kind\n";
    close $file or die $!;
    exit 2 if $kind eq 'alpha' && !-f "$dir/retried-alpha";
} elsif ($visit eq 'testing' || $visit eq 'reviewing') {
    my $candidate=$refs->{candidate};
    my @names=$req->{definition} eq 'telos-actualization' ? qw(alpha beta gamma) : ($work->{instructions});
    for my $name (@names) { system('git','cat-file','-e',"$candidate:$name.txt")==0 or die "Missing $name in candidate" }
    $result->{candidate}=$candidate;
    if ($visit eq 'testing') { $result->{report}='Verified candidate' }
    else { die "Missing report" unless $refs->{report}; $result->{verdict}='Reviewed candidate' }
} else { die "Unknown visit $visit" }
open my $out,'>',$path or die $!;
print {$out} encode_json({result=>{ok=>{refs=>$result,extra_refs=>[]}}});
close $out or die $!;
MOCK
chmod(0700,"$dir/at","$dir/codex")==2 or die $!;
make_path('.servitor');
my $configuration = {spec_id=>$spec->{id},target=>'refs/heads/delivery',provider=>'codex',parallel=>2};
put('.servitor/actualization.json',encode_json($configuration));
put('.servitor/workflows.json',encode_json({version=>1,recovery=>{provider=>'fixture-unavailable'}}));
my $failed = one('step')->{instance};
one(qw(workflow transition apply --id),$failed,
    qw(--expected 0 --name execution_failed --operation-id planning-failure --ref), 'failure=Invalid structured provider result');
is(one('step')->{status},'idle','failed planning does not silently retry');
is(scalar(rows(qw(telos work list))),0,'failed planning created no Work to replay');
my @retry = (qw(actualization retry --instance),$failed);
my $replacement = one(@retry);
isnt($replacement->{instance},$failed,'explicit retry creates a new planning attempt');
is_deeply(one(@retry),$replacement,'replaying the retry command returns the same attempt');
my $parent;
my $replayed;
my $resumed;
my $deadline=time+140;
while (time<$deadline) {
    my $step=one(qw(step));
    die $step->{blocker} if $step->{blocker};
    die $step->{detail} if ($step->{event}//'') eq 'blocked';
    ($parent)=grep { $_->{id} eq $replacement->{instance} } rows(qw(workflow instance list));
    if ($parent && $parent->{state} eq 'materializing' && !$replayed++) {
        my $receipt=Actualization::all_refs($parent);
        my $first=decode_json($receipt->{manifest})->{items}[0];
        Actualization::work($receipt,$first->{work_id},$first->{instructions},$first->{criteria});
        is(scalar(grep { $_->{definition} eq 'telos-planned-work' } rows(qw(workflow instance list))),0,
            'simulated crash after Work creation leaves no eligible workflow');
    }
    if (!$resumed && $parent && $parent->{state} eq 'executing') {
        my %child = map { ($_->{refs}{title} // '')=>$_ } grep { ($_->{refs}{parent} // '') eq $parent->{id} }
            rows(qw(workflow instance list));
        my ($alpha,$beta,$gamma) = @child{qw(alpha beta gamma)};
        if ($alpha && $beta && $beta->{state} eq 'done') {
            my $action = one(qw(action list --instance),$alpha->{id});
            if ($action && $action->{state} eq 'recovery_blocked') {
                my $node = one(qw(telos graph --node),"workflow:$gamma->{id}");
                is($gamma->{state},'awaiting_inputs','failure leaves the dependent eligible for a later retry');
                is($node->{blocked_by}{title},'alpha','canvas projection identifies the failed prerequisite');
                ok(!-f "$dir/started-gamma",'dependent has not entered an executor');
                my $checkpoint = $action->{data}{workspace_revision};
                ok($checkpoint,'failed attempt retained a checkpoint');
                is(git('show',"$checkpoint:alpha.txt"),'alpha','checkpoint includes unfinished work');

                if ($ENV{SERVITOR_TEST_CURRENT_DEPENDENCIES}) {
                    my $retry = one(qw(telos graph --node),"workflow:$alpha->{id}")->{retry};
                    my $receipt = one(qw(workflow retry --id),$retry->{action},'--attempt',$retry->{attempt},
                        '--expected',$retry->{visit},qw(--operation-id 3ba02c42-f7c8-4355-a716-9f128c62b3e8));
                    is($receipt->{state},'prepared','Retry resumes a settled failure directly from its checkpoint');
                    put("$dir/retried-alpha",'');
                    is(one(qw(action show),$action->{id})->{data}{required_workspace_revision},
                        $checkpoint,'retry pins the checkpoint on the existing visit');
                    $resumed = 1;
                    next;
                }

                # Reproduce records made by the older controller before this fix.
                Actualization::one(qw(workflow transition apply --id),$alpha->{id},'--expected',$alpha->{sequence},
                    '--operation-id',$action->{id},qw(--name execution_failed --ref),"failure=$action->{id}");
                Actualization::transition($gamma,'cancel',{reason=>'A required predecessor did not integrate'});
                Actualization::transition($parent,'block',{reason=>'At least one Work item did not integrate'});
                StateDB::transaction("$dir/state/servitor/servitor.sqlite3",
                    "UPDATE actions SET state='applied',blocker=NULL WHERE id=" . Runs::quote_sql($action->{id}) . ';');

                make_path('.servitor/providers');
                put('.servitor/providers/implementer',"#!/bin/sh\nexec \"\$SERVITOR_BUILTIN_PROVIDERS/codex\" \"\$@\"\n");
                chmod 0700,'.servitor/providers/implementer' or die $!;
                $configuration->{providers} = {implementation=>'implementer'};
                put('.servitor/actualization.json',encode_json($configuration));
                my $legacy = one(qw(telos graph --node),"workflow:$alpha->{id}")->{retry};
                ok($legacy->{available},'the failed legacy node exposes Retry');
                my @resume = (qw(workflow retry --id),$legacy->{action},'--attempt',$legacy->{attempt},
                    '--expected',$legacy->{visit},qw(--operation-id 3ba02c42-f7c8-4355-a716-9f128c62b3e8));
                my $receipt = one(@resume);
                is_deeply(one(@resume),$receipt,'replay returns the original retry intent');
                put("$dir/retried-alpha",'');
                is(one('step')->{event},'delivery_retry_resumed','controller reopens the existing batch');
                is(one(qw(workflow instance show --id),$parent->{id})->{state},'executing','the original batch is running again');
                is(one(qw(workflow instance show --id),$gamma->{id})->{state},'awaiting_inputs','the original dependent is waiting again');
                my $retry = one(qw(action show),$receipt->{attempt});
                is($retry->{data}{required_workspace_revision},$checkpoint,'retry pins the original checkpoint');
                is($retry->{data}{provider},'implementer','explicit retry adopts the configured implementation provider');
                ok(!-f "$dir/started-gamma",'dependent still waits for integration');
                my @history = rows(qw(workflow transition history --id),$gamma->{id});
                is_deeply([map { $_->{name} } @history],[qw(cancel resume_delivery)],'the previous cancellation remains in history');
                $resumed = 1;
                next;
            }
        }
    }
    die "Actualization rejected\n" if $parent && $parent->{state} =~ /\A(?:blocked|rejected)\z/;
    last if $parent && $parent->{state} eq 'done' && ($step->{event}//'') eq 'obligation_assessed';
    sleep .05 if $step->{status};
}
is($parent->{state},'done','planned batch independently verified and integrated');
ok(-f "$dir/started-alpha" && -f "$dir/started-beta" && -f "$dir/started-gamma",'independent work overlapped and its dependent ran');
my $integrated=git(qw(rev-parse refs/heads/delivery));
isnt($integrated,$base,'delivery advanced');
is(git(qw(rev-parse HEAD)),$base,'operator checkout was not moved');
for my $name (qw(alpha beta gamma)) { is(git('show',"$integrated:$name.txt"),$name,"combined source contains $name") }
my $satisfaction=one(@ob,'list',@subject,'--source',$integrated);
is($satisfaction->{status},'satisfied','Telos assesses exact integrated source');
like($satisfaction->{evidence},qr/^workflow:actualization-/,'assessment points to delivery receipt');
for (1..3) { one(qw(step)) }
is(scalar(grep { $_->{definition} eq 'telos-actualization' } rows(qw(workflow instance list))),2,'repeat reconciliation preserves one original and one retry');
my $graph=one(qw(telos graph));
is(scalar(grep { $_->{relation} eq 'planned' } @{$graph->{edges}}),3,'workflows project the three planned children');
is(scalar(grep { $_->{relation} eq 'prerequisite' } @{$graph->{edges}}),1,'graph exposes the actual prerequisite');
is(scalar(rows(qw(telos work list))),4,'materialization replay reused the partially recorded Work');
git(qw(commit -qm unrelated --allow-empty));
my $changed=git(qw(rev-parse HEAD));
my $stale=one(@ob,'list',@subject,'--source',$changed);
is($stale->{status},'unknown','different source needs new applicable evidence');
is($stale->{reason},'stale_evidence','stale observation is distinguishable from missing evidence');
my $plan = {
    version=>1, dispositions=>[],
    items=>[map { { id=>$_, mode=>'implement', instructions=>$_, criteria=>$_,
         priority=>1, obligations=>['example'], requires=>[$_ eq 'a' ? 'b' : 'a'], resources=>[] } } qw(a b)],
};
eval { Actualization::manifest($parent,{gaps=>encode_json([$stale]),plan=>encode_json($plan)},[]) };
like($@,qr/cyclic dependency/,'cyclic planning result rejected before Work materialization');
done_testing();
