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

my $cli = abs_path("$FindBin::Bin/../bin/servitor");
my $renamed = $ENV{SERVITOR_RENAMED_DELIVERY};
my $dir = tempdir(CLEANUP=>1);
END { chdir '/' }
local $ENV{XDG_STATE_HOME} = "$dir/state";
local $ENV{PATH} = "$dir:$ENV{PATH}";
local $ENV{INTENT_TEST} = $dir;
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
sub reject { system($cli,@_) != 0 }
sub interview { one(qw(telos interview show --id intent)) }
sub until_step {
    my ($check) = @_;
    my $deadline = time + 95;
    while (time < $deadline) {
        my $receipt = one('step');
        die $receipt->{blocker} if $receipt->{blocker};
        die $receipt->{detail} if ($receipt->{event} // '') eq 'blocked';
        my $found = $check->($receipt);
        return $found if $found;
        sleep .03 if $receipt->{status};
    }
    die "Controller did not reach expected state: " . encode_json([rows(qw(workflow instance list))]) . "\n";
}

git(qw(init -q));
git(qw(config user.name Fixture));
git(qw(config user.email fixture@example.test));
git(qw(commit -qm base --allow-empty));
git(qw(branch delivery));
git(qw(branch other));
my $base = git(qw(rev-parse HEAD));
put("$dir/brief","Give the command useful output.\n");
put("$dir/answer","Produce alpha, beta, and something that consumes alpha.\n");
put("$dir/changes","Make that criterion explicit about the combined result.\n");
put("$dir/at",<<'AT');
#!/bin/sh
set -eu
file=$(mktemp "$INTENT_TEST/at.XXXXXXXX")
cat > "$file"
(sh "$file"; rm -f "$file") </dev/null >>"$INTENT_TEST/scheduled.log" 2>&1 &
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
my ($line)=$input =~ /^({"contracts".*})$/m;
my $req=decode_json($line);
my ($path)=map { $ARGV[$_+1] } grep { $ARGV[$_] eq '--output-last-message' } 0..$#ARGV;
my ($visit,$refs,$work)=@$req{qw(visit refs work)};
my %adapter = (assessing=>'prioritizer',planning=>'prioritizer',implementing=>'implementer',
    testing=>'validator',reviewing=>($ENV{SERVITOR_RENAMED_DELIVERY} ? 'copied-reviewer' : 'reviewer'));
die "Wrong adapter for $visit: $ENV{SERVITOR_WORKER}" unless $ENV{SERVITOR_WORKER} =~ m{/\Q$adapter{$visit}\E\z};
my ($outcome,$result)=('ok',{});
if ($visit eq 'assessing') {
    die "Interview conflates criteria with publication" unless $input =~ /Leave target advancement and delivery receipts to the controller/;
    if (!$req->{sequence}) {
        $outcome='ask';
        $result->{questions}='What outputs should the command produce?';
    } else {
        $outcome='propose';
        $result->{draft}="Produce the agreed command outputs.\n";
        $result->{obligations}=encode_json({version=>1,obligations=>[{
            id=>'outputs',scope=>'repository',
            criterion=>$refs->{changes} ? 'The combined result contains alpha, beta, and a consumer of alpha.'
                : 'The result contains alpha, beta, and a consumer of alpha.',
        }]});
    }
} elsif ($visit eq 'planning') {
    die "Planner lacks the prepublication boundary" unless $input =~ /criteria so they can be checked against a candidate before publication/;
    my $gaps=decode_json($refs->{gaps});
    die "Approved gap missing" unless @$gaps == 1 && $gaps->[0]{obligation} eq 'outputs'
        && $gaps->[0]{criterion} =~ /combined result/;
    $result->{plan}=encode_json({version=>1,dispositions=>[],items=>[map {
        {id=>$_,mode=>'implement',instructions=>$_,criteria=>"Verify $_",priority=>1,
         obligations=>['outputs'],requires=>($_ eq 'gamma' ? ['alpha'] : []),resources=>[]}
    } qw(alpha beta gamma)]});
} elsif ($visit eq 'implementing') {
    my $kind=$work->{instructions};
    my $dir=$ENV{INTENT_TEST};
    open my $marker,'>',"$dir/started-$kind" or die $!;
    close $marker or die $!;
    if ($kind eq 'alpha' || $kind eq 'beta') {
        my $other=$kind eq 'alpha' ? 'beta' : 'alpha';
        for (1..200) { last if -f "$dir/started-$other"; sleep .05 }
        die "Independent work did not overlap" unless -f "$dir/started-$other";
    }
    die "Dependent work lacks alpha" if $kind eq 'gamma' && !-f 'alpha.txt';
    open my $file,'>',"$kind.txt" or die $!;
    print {$file} "$kind\n";
    close $file or die $!;
} elsif ($visit eq 'testing' || $visit eq 'reviewing') {
    die "Verifier lacks the prepublication boundary" unless $input =~ /delivery branch still points to its previous commit at this stage/;
    my $candidate=$refs->{candidate};
    my @names=($refs->{delivery_role}//'') eq 'batch' ? qw(alpha beta gamma) : ($work->{instructions});
    for my $name (@names) { system('git','cat-file','-e',"$candidate:$name.txt")==0 or die "Missing $name in candidate" }
    $result->{candidate}=$candidate;
    if ($visit eq 'testing') { $result->{report}='Verified candidate' }
    else { die "Missing report" unless $refs->{report}; $result->{verdict}='Reviewed candidate' }
} else { die "Unknown visit $visit" }
open my $out,'>',$path or die $!;
print {$out} encode_json({result=>{$outcome=>{refs=>$result,extra_refs=>[]}}});
close $out or die $!;
MOCK
chmod(0700,"$dir/at","$dir/codex")==2 or die $!;
make_path('.servitor/providers');
my %providers = (planning=>'prioritizer',implementation=>'implementer',testing=>'validator',review=>'reviewer');
for my $provider (values %providers,'copied-reviewer') {
    put(".servitor/providers/$provider", <<'ALIAS');
#!/bin/sh
exec "$SERVITOR_BUILTIN_PROVIDERS/codex" "$@"
ALIAS
    chmod 0700, ".servitor/providers/$provider" or die $!;
}
sub configure {
    my ($branch,%overrides)=@_;
    if ($renamed) {
        open my $source,'<:raw',"$FindBin::Bin/../workflows/telos-delivery.json" or die $!;
        my $artifact = decode_json(do { local $/; <$source> });
        $artifact->{id} = 'copied-campaign';
        $artifact->{children}{work}{id} = 'copied-work';
        $artifact->{subscriptions}[0]{prepare}{target} = "refs/heads/$branch";
        $artifact->{policy}{states}{planning}{provider} = 'prioritizer';
        $artifact->{policy}{states}{testing}{provider} = 'validator';
        $artifact->{policy}{states}{reviewing}{provider} = $overrides{reviewer} // 'copied-reviewer';
        my $work = $artifact->{children}{work}{policy}{states};
        $work->{implementing}{provider} = 'implementer';
        $work->{testing}{provider} = 'validator';
        $work->{reviewing}{provider} = $overrides{reviewer} // 'copied-reviewer';
        put('.servitor/copied-delivery.json',encode_json($artifact));
        put('.servitor/workflows.json',encode_json({version=>1,workflows=>{campaign=>'.servitor/copied-delivery.json'}}));
        return;
    }
    put('.servitor/actualization.json',encode_json({
        mode=>'approved-specs',target=>"refs/heads/$branch",providers=>\%providers,parallel=>2,%overrides,
    }));
}
my @start = (qw(telos interview start --id intent --title Output --brief-file),"$dir/brief");
unless ($renamed) {
    configure('delivery',providers=>{%providers,review=>'missing-adapter'});
    ok(reject(@start),'unknown adapter in a stage is rejected before starting an interview');
    configure('delivery',providers=>{planning=>'prioritizer'});
    ok(reject(@start),'without a default every stage requires a provider');
    configure('delivery',providers=>{%providers,reveiw=>'reviewer'});
    ok(reject(@start),'unknown stage is rejected before starting an interview');
    configure('delivery',provider=>'prioritizer',providers=>{implementation=>'implementer',testing=>'validator',review=>'reviewer'});
    is(one(@start)->{revision},2,'stage overrides can inherit the default provider');
}
configure('delivery');
is(one(@start)->{revision},2,'map-only configuration preserves the same interview on replay');
until_step(sub { interview()->{state} eq 'awaiting_answer' });
one(qw(telos interview answer --id intent --expected 1 --operation-id answer --answer-file),"$dir/answer");
my $first=until_step(sub { my $s=interview(); $s->{state} eq 'awaiting_review' ? $s : undef });
is($first->{delivery_target},'refs/heads/delivery','proposal shows the authorized target');
is($first->{obligations}[0]{id},'outputs','criteria are visible before approval');
one(qw(telos interview request-changes --id intent --operation-id change --expected),$first->{sequence},'--changes-file',"$dir/changes");
my $review=until_step(sub { my $s=interview(); $s->{state} eq 'awaiting_review' ? $s : undef });
is($review->{draft},$first->{draft},'criteria-only revision preserves the Markdown');
isnt($review->{draft_revision},$first->{draft_revision},'criteria-only revision changes the approval digest');
my @approve=(qw(telos interview approve --id intent --expected),$review->{sequence},qw(--operation-id approved --draft-revision));
ok(reject(@approve,$first->{draft_revision}),'old criteria digest cannot approve the new proposal');
configure('other');
ok(reject(@approve,$review->{draft_revision}),'changed target invalidates pending approval');
is(one(@start)->{revision},2,'replayed start retains its original interview mode');
is(interview()->{delivery_target},'refs/heads/delivery','replayed start retains its original target');
configure('delivery');
is(scalar rows(qw(telos delivery list)),0,'review does not start delivery');
is(scalar rows(qw(telos work list)),0,'operator has created no Work');
my $approval=one(@approve,$review->{draft_revision});
ok(reject(qw(telos spec admit --interview intent --approval approved --operation-id unreserved)),
    'publication cannot be admitted under an unrelated operation');
until_step(sub { ($_[0]{event} // '') eq 'effect_apply_intent' });
is(scalar rows(qw(telos spec list)),0,'no partial spec before publication');

my ($sqlite)=grep {-x $_} map {"$_/sqlite3"} split /:/,$ENV{PATH};
mkdir "$dir/cut" or die $!;
symlink "$FindBin::Bin/servitor-test-sqlite","$dir/cut/sqlite3" or die $!;
{
    local $ENV{PATH}="$dir/cut:$ENV{PATH}";
    local @ENV{qw(SERVITOR_TEST_SQLITE SERVITOR_TEST_CUT SERVITOR_TEST_CUT_MARKER)}=($sqlite,'effect_receipt',"$dir/killed");
    system($cli,'step');
}
ok(-f "$dir/killed",'controller interrupted after committed publication but before effect receipt');
my $published=one(qw(telos spec list));
my $spec_ref="telos:spec:$published->{id}:1";
my @obligation=(qw(telos obligation list --spec-id),$published->{id},qw(--revision 1 --source));
is(one(@obligation,$base)->{reason},'missing_evidence','complete approved obligations were atomically published');
my $admission=one(qw(telos delivery list));
is($admission->{state},'queued','admission is visible before a planner is dispatched');
my $published_event = one(qw(telos event list));
is_deeply([@$published_event{qw(subject criteria approval admission)}],
    [$spec_ref,$spec_ref,'approved',$admission->{id}],'approved publication emits the pinned spec, criteria, and approval');
is_deeply(one(@approve,$review->{draft_revision}),$approval,'approval replays after publication');
ok(one(qw(telos graph --node),$spec_ref)->{delivery},'canvas detail exposes the durable admission');

if ($renamed) {
    local $ENV{PATH}="$dir/cut:$ENV{PATH}";
    local @ENV{qw(SERVITOR_TEST_SQLITE SERVITOR_TEST_CUT SERVITOR_TEST_CUT_MARKER)} =
        ($sqlite,'subscription_started',"$dir/subscription-cut");
    for (1..12) {
        open my $step,'-|',$cli,'step' or die $!;
        1 while <$step>;
        close $step;
        last if -f "$dir/subscription-cut";
    }
    ok(-f "$dir/subscription-cut",'interrupted after the copied workflow started but before its subscription receipt');
}
until_step(sub { ($_[0]{event} // '') eq 'planning_requested' });
if ($renamed) {
    configure('delivery',reviewer=>'reviewer');
} else {
    configure('delivery',provider=>'prioritizer',providers=>{implementation=>'implementer',testing=>'validator',review=>'reviewer'});
}
my $done=until_step(sub {
    my ($d)=rows(qw(telos delivery list));
    return $d if $d && $d->{state} eq 'delivered';
    die $d->{reason} if $d && $d->{state} eq 'blocked';
    return;
});
my $tip=git(qw(rev-parse refs/heads/delivery));
isnt($tip,$base,'approved intent advances the authorized branch');
is($done->{source},$tip,'delivery receipt identifies the exact commit');
is(git(qw(rev-parse HEAD)),$base,'delivery leaves the checkout branch in place');
for my $name (qw(alpha beta gamma)) { is(git('show',"$tip:$name.txt"),$name,"combined result contains $name") }
is(one(@obligation,$tip)->{status},'satisfied','approved criteria verified at the integrated source');
my @parents=grep { ($_->{refs}{delivery_role}//'') eq 'batch' } rows(qw(workflow instance list));
is(scalar @parents,1,'restart leaves exactly one batch');
is(one(qw(project subscriptions))->{instance},$parents[0]{id},'default delivery starts through the publication subscription');
if ($renamed) {
    like($parents[0]{definition},qr/^copied-campaign-/,'the renamed definition owns the delivery');
    my @children = grep { ($_->{refs}{parent}//'') eq $parents[0]{id} } rows(qw(workflow instance list));
    is(scalar @children,3,'the renamed definition owns all planned work');
    ok(!grep($_->{definition} !~ /^copied-work-/,@children),'the copy also selects its own child definition');
    is(one(qw(project subscriptions))->{selection},'campaign','the copy uses an ordinary project subscription');
    my ($action) = grep { $_->{data}{visit} eq 'reviewing' } rows(qw(action list --instance),$parents[0]{id});
    is($action->{data}{provider},'copied-reviewer','the in-flight copy keeps its pinned review provider after an edit');
} else {
    is_deeply(decode_json($parents[0]{refs}{providers}),\%providers,'the batch records all four provider selections');
}
is(scalar rows(qw(telos spec list)),1,'restart leaves exactly one published spec');
is(scalar rows(qw(telos delivery list)),1,'restart leaves exactly one admission');
ok(reject(qw(telos obligation define --spec-id),$published->{id},qw(--revision 1 --id unreviewed --scope test --criterion extra)),
    'an approved set cannot gain an unreviewed criterion');
is(interview()->{delivery}{source},$tip,'interview links to the delivered commit');
one(qw(telos spec publish --title Imported --body-file),"$dir/brief");
is(scalar rows(qw(telos delivery list)),1,'ordinary spec publication does not create an admission');
if ($renamed) {
    one('step') for 1..3;
    is(scalar(grep { $_->{state} eq 'started' } rows(qw(project subscriptions))),1,'plain publication cannot start the copied delivery');
    done_testing();
    exit;
}

git(qw(update-ref refs/heads/delivery),git('commit-tree',"$tip^{tree}",'-p',$tip,'-m','External change'),$tip);
one('step') for 1..3;
is(one(qw(telos delivery list))->{state},'delivered','later target commits do not reopen delivered intent');

sub fixture_admission {
    my ($id,$spec,$rev) = @_;
    my @base = $spec ? ('--spec-id',$spec,'--expected',$rev) : ('--title',$id);
    one(qw(telos interview start --id),$id,'--brief-file',"$dir/brief",@base);
    my $refs = "$dir/$id.json";
    put($refs,encode_json({draft=>'Fixture proposal',obligations=>encode_json({
        version=>1,obligations=>[{id=>'outputs',scope=>'repository',criterion=>'The combined result has outputs.'}],
    })}));
    one(qw(workflow transition apply --id),$id,qw(--expected 0 --name propose --operation-id proposal --refs-file),$refs);
    my $draft = one(qw(telos interview show --id),$id);
    one(qw(telos interview approve --id),$id,qw(--expected 1 --operation-id approved --draft-revision),$draft->{draft_revision});
    my $op = "publish-$id";
    one(qw(workflow transition reserve --id),$id,qw(--expected 2 --name publish --operation-id),$op);
    my $receipt = one(qw(telos spec admit --interview),$id,qw(--approval approved --operation-id),$op);
    is_deeply(one(qw(telos spec admit --interview),$id,qw(--approval approved --operation-id),$op),$receipt,"replaying publication for $id");
    put($refs,encode_json({
        candidate=>$draft->{draft_revision},release=>"telos:spec:$receipt->{spec_id}:$receipt->{revision}",
    }));
    one(qw(workflow transition apply --id),$id,qw(--expected 2 --name publish --operation-id),$op,'--refs-file',$refs);
    return $receipt;
}
my $older=fixture_admission('earlier-revision',$published->{id},1);
my $independent=fixture_admission('other-brief');
my $lane=one('step');
is($lane->{event},'planning_requested','starts the earliest approved admission');
is(one(qw(workflow instance show --id),$lane->{instance})->{refs}{admission},$older->{admission},'planning pins the earlier revision');
my $newer=fixture_admission('newer-revision',$published->{id},2);
is(one('step')->{event},'cancel','newer approval cancels the unsent older planning visit');
is(one('step')->{state},'superseded','older admission closes without reopening');
my $next=one('step');
is($next->{event},'planning_requested','another queued admission can proceed');
is(one(qw(workflow instance show --id),$next->{instance})->{refs}{admission},$independent->{admission},'the independent brief keeps its place in line');
my ($queued)=grep { $_->{id} eq $newer->{admission} } rows(qw(telos delivery list));
is($queued->{state},'queued','the new revision waits for the shared delivery target');
configure('other');
is(one('step')->{event},'cancel','revoking the target authorization cancels the live admission');
is(one('step')->{state},'blocked','revoked admission exposes a terminal blocker');
is(git(qw(rev-parse refs/heads/other)),$base,'revocation cannot publish to the replacement target');
configure('delivery');
my $failed = one('step')->{instance};
one(qw(workflow transition apply --id),$failed,
    qw(--expected 0 --name execution_failed --operation-id planning-failure --ref), 'failure=Invalid structured provider result');
is(one('step')->{state},'blocked','failed planning settles its approval as blocked');
my @retry = (qw(actualization retry --instance),$failed);
configure('delivery',providers=>{%providers,review=>'validator'});
ok(reject(@retry),'retry rejects changes to a pinned stage provider');
configure('delivery');
my $replacement = one(@retry);
is_deeply(one(@retry),$replacement,'retry replays the same fresh planning instance');
is_deeply(decode_json(one(qw(workflow instance show --id),$replacement->{instance})->{refs}{providers}),
    \%providers,'retry preserves the original provider map');
is(one('step')->{event},'delivery_admission_reopened','restart reconciles the retry with the original approval');
my ($retried) = grep { $_->{id} eq $newer->{admission} } rows(qw(telos delivery list));
is($retried->{instance},$replacement->{instance},'delivery status follows the new planning attempt');
is($retried->{state},'planning','the existing approval returns to planning without a new revision');
done_testing();
