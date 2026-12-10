#!/usr/bin/env perl
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use JSON::PP;
use StateDB;
use Test::More;
use Time::HiRes qw(sleep time);

my $cli = abs_path("$FindBin::Bin/../bin/servitor");
my $tmp = tempdir(CLEANUP=>1);
END { chdir '/' }
chdir $tmp or die $!;
local $ENV{PATH} = "$tmp:$ENV{PATH}";
local $ENV{XDG_STATE_HOME} = "$tmp/state";
local $ENV{ROLE_TEST} = $tmp;
my $policy_path = 'policy.json';

sub put {
    open my $fh, '>:raw', $_[0] or die "$_[0]: $!";
    print {$fh} $_[1] or die $!;
    close $fh or die $!;
}
sub get {
    open my $fh, '<:raw', $_[0] or die "$_[0]: $!";
    local $/;
    return <$fh>;
}
sub rows {
    open my $fh, '-|', $cli, @_ or die $!;
    my @results = map { decode_json($_) } <$fh>;
    close $fh or die "@_ failed\n";
    return @results;
}
sub one { my ($row) = rows(@_); return $row }
sub cmd { system(@_) == 0 or die "@_ failed\n" }
sub until_step {
    my ($check) = @_;
    my $deadline = time + 60;
    while (time < $deadline) {
        my $event = one(qw(step --policy),$policy_path);
        return $event if $check->($event);
        sleep .02 if $event->{status};
    }
    die "Controller did not reach expected state: " . encode_json([rows(qw(action list))]) . "\n";
}
sub state {
    my ($instance,$sequence,$state) = @_;
    return until_step(sub {
        my ($event) = @_;
        return unless ($event->{state} // '') eq $state && $event->{action};
        my $action = one(qw(action show),$event->{action});
        return $action->{instance} eq $instance && $action->{sequence} == $sequence;
    })->{action};
}
sub prefix {
    my ($instance,$seq,$adapter) = @_;
    my $prompt = get("$tmp/$instance-$seq-$adapter.prompt");
    my ($roles) = $prompt =~ /\A(.*?)STAGE:/s;
    return $roles;
}

cmd(qw(git init -q));
cmd(qw(git config user.name Fixture));
cmd(qw(git config user.email fixture@example.test));
cmd(qw(git commit -qm base --allow-empty));
mkdir 'roles' or die $!;
my $common = "Common rules\r\n";
my $worker = "Original worker instructions\n";
my $reviewer = "Review instructions\n";
put('roles/common.md',$common);
put('roles/worker.md',$worker);
put('roles/review.md',$reviewer);
put('at', <<'AT');
#!/bin/sh
if [ "${ROLE_TEST_ASYNC:-}" = 1 ]; then
    script=$(mktemp "$ROLE_TEST/queued.XXXXXXXX")
    cat > "$script"
    (sh "$script"; rm -f "$script") </dev/null >> "$ROLE_TEST/scheduled.log" 2>&1 &
else
    sh || :
fi
printf "job 9 at now\n" >&2
AT
put('codex', <<'PROVIDER');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
local $/;
my $prompt = <STDIN>;
my ($line) = $prompt =~ /^({"contracts".*})$/m;
my $r = decode_json($line);
my ($instance,$sequence) = @$r{qw(instance sequence)};
my $adapter = $0 =~ /copilot\z/ ? 'copilot' : 'codex';
my $resume = grep { $_ eq 'resume' } @ARGV;
my $file = "$ENV{ROLE_TEST}/$instance-$sequence-$adapter";
open my $out, '>:raw', "$file.prompt" or die $!;
print {$out} $prompt;
close $out or die $!;
open $out, '>', "$file.mode" or die $!;
print {$out} $resume ? 'resume' : 'fresh';
close $out or die $!;
sleep 60 if $instance eq 'stopped' && $adapter eq 'codex';
exit 1 if $instance eq 'reassigned' && $adapter eq 'codex';
my $outcome = $instance =~ /\Areworked/ && !$sequence ? 'ready'
    : $r->{visit} eq 'review' ? 'reject' : 'done';
my $refs = $outcome eq 'reject' ? {findings=>'review evidence',candidate=>$r->{refs}{candidate}} : {};
if ($adapter eq 'copilot') {
    print encode_json({outcome=>$outcome,refs=>$refs}),"\n";
    exit;
}
my ($result) = map { $ARGV[$_+1] } grep { $ARGV[$_] eq '--output-last-message' } 0..$#ARGV;
open $out,'>',$result or die $!;
print {$out} encode_json({result=>{$outcome=>{refs=>$refs,extra_refs=>[]}}});
close $out or die $!;
print encode_json({type=>'thread.started',thread_id=>'1d758e82-2abd-4c12-8fa9-e775ff589cdf'}),"\n";
PROVIDER
chmod 0700, 'at','codex' or die $!;
symlink 'codex','copilot' or die $!;
make_path('.servitor/providers');
for my $provider (qw(reviewer copilot)) {
    put(".servitor/providers/$provider", "#!/bin/sh\nexec copilot \"\$@\"\n");
    chmod 0700, ".servitor/providers/$provider" or die $!;
}
put('md',"Work instructions\n");
my $spec = one(qw(telos spec publish --title Task --body-file md));
sub work {
    return one(qw(telos work create --spec-id),$spec->{id},
        qw(--spec-revision 1 --instructions-file md --criteria-file md),@_);
}
put('def.json',encode_json({
    initial=>'worker',states=>[qw(worker review done)],terminal=>['done'],transitions=>[
        {from=>'worker',name=>'submit',to=>'review',requires=>['candidate']},
        {from=>'review',name=>'reject',to=>'worker',requires=>[qw(findings candidate)]},
        {from=>'worker',name=>'finish',to=>'done',requires=>[]},
    ],
}));
one(qw(workflow definition publish --id flow --expected 0 --file def.json));
put('policy.json',encode_json({
    definition=>'flow',
    role_bindings=>{
        common=>['roles/common.md'],
        rules=>[
            {scope=>'activity',all=>['reviewer'],files=>['roles/review.md']},
            {scope=>'task',all=>['backend'],files=>['roles/worker.md']},
            {scope=>'task',all=>['backend'],files=>['roles/unused.md']},
        ],
    },
    states=>{
        worker=>{provider=>'codex',prompt=>'STAGE: implement',candidate_transition=>'submit',outcomes=>{ready=>'submit',done=>'finish',executor_error=>undef}},
        review=>{provider=>'codex',prompt=>'STAGE: review',tags=>['reviewer'],outcomes=>{reject=>'reject'}},
    },
}));
sub start_work {
    my ($instance,$work) = @_;
    one(qw(workflow instance start --id),$instance,qw(--definition flow --revision 1 --ref),"work=$work->{ref}");
}

my $work = work(qw(--tag backend --tag other --tag backend));
is_deeply($work->{tags},[qw(backend other)],'task tags are a set');
my @revise = (qw(telos work revise --id),$work->{id},qw(--instructions-file md --criteria-file md));
is_deeply(one(@revise,qw(--expected 1))->{tags},[qw(backend other)],'revision inherits tags');
is_deeply(one(@revise,qw(--expected 2 --clear-tags))->{tags},[],'revision can clear tags');
is_deeply(one(qw(telos resolve --ref),$work->{ref})->{tags},[qw(backend other)],'old work retains its pinned tags');
is_deeply(work('--tag',"\xc3\xa6")->{tags},["\x{e6}"],'UTF-8 task tags round-trip');

start_work('reassigned',$work);
my $id = state('reassigned',0,'prepared');
my $binding = one(qw(action show),$id)->{data}{role_binding};
is_deeply($binding->{rule},{scope=>'task',index=>1},'first matching task rule applies');
ok(!exists $binding->{files}[0]{base64},'inspection exposes provenance without the instruction body');

# Each step starts a new controller process. Remove the source after persistence
# and before any launch. The first executor deliberately fails after capture.
unlink 'roles/worker.md' or die $!;
state('reassigned',0,'running');
my $expected = "[Role: roles/common.md]\n$common\n\n[Role: roles/worker.md]\n$worker\n\n";
is(prefix('reassigned',0,'codex'),$expected,'restart after preparation delivers the exact pinned prefix');
is(one(qw(run show),$id)->{state},'failed','outgoing provider failed before reassignment');

my $assign = one(qw(action reassign),$id,qw(--expected-launch),$id,qw(--provider reviewer));
isnt($assign->{launch_id},$id,'reassignment issues a new launch identity');
is_deeply(one(qw(action reassign),$id,qw(--expected-launch),$id,qw(--provider reviewer)),$assign,'lost reassignment response replays');
is($assign->{role_bundle_digest},$binding->{digest},'replacement receipt retains the binding digest');
state('reassigned',0,'launch_requested');
my $assigned = one(qw(action show),$id)->{data};
is_deeply($assigned->{role_binding},$binding,'reassignment preserves the activity binding');
is(scalar rows(qw(queue first --id),$assigned->{queue_id},qw(--claim-token),$id),0,'old claim is fenced');
ok(one(qw(queue first --id),$assigned->{queue_id},qw(--claim-token),$assign->{launch_id}),'new launch owns the existing queue item');
state('reassigned',0,'applied');
is(prefix('reassigned',0,'copilot'),$expected,'project-local replacement provider receives identical pinned bytes');
is(one(qw(action show),$id)->{data}{result}{role_bundle_digest},$binding->{digest},'result links to the role digest');

put('roles/worker.md',$worker);
put('md',"Different Work instructions and a different workspace\n");
start_work('independent',work(qw(--tag backend)));
my $other = state('independent',0,'applied');
isnt($other,$id,'independent activity has its own identity');
is(prefix('independent',0,'codex'),$expected,'different task has a byte-identical role prefix');

start_work('reworked',work(qw(--tag backend)));
state('reworked',0,'applied');
my $review = state('reworked',1,'applied');
is(one(qw(action show),$review)->{data}{role_binding}{rule}{scope},'activity','review activity overrides task default');
is(prefix('reworked',1,'codex'),"[Role: roles/common.md]\n$common\n\n[Role: roles/review.md]\n$reviewer\n\n",
    'review has the same common prefix followed by its own role');
is(get("$tmp/reworked-1-codex.mode"),'fresh','review starts a separate provider session');

my $return = state('reworked',2,'prepared');
my $return_data = one(qw(action show),$return)->{data};
ok($return_data->{source_attempt},'compatible prior provider and bundle can resume');
put('roles/worker.md',"Changed instructions after preparation\n");
state('reworked',2,'applied');
is(get("$tmp/reworked-2-codex.mode"),'resume','provider resumed the compatible session');
is(prefix('reworked',2,'codex'),$expected,'provider session resume uses pinned bytes after file edit');

put('roles/worker.md',$worker);
start_work('reworked-new-role',work(qw(--tag backend)));
state('reworked-new-role',0,'applied');
state('reworked-new-role',1,'applied');
put('roles/worker.md',"New role revision\n");
my $different = state('reworked-new-role',2,'prepared');
ok(!one(qw(action show),$different)->{data}{source_attempt},'an incompatible role digest cannot reuse the worker session');
state('reworked-new-role',2,'applied');
is(get("$tmp/reworked-new-role-2-codex.mode"),'fresh','changed role starts a fresh provider session on the next visit');

put('roles/worker.md',$worker);
start_work('stopped',work(qw(--tag backend)));
my $stopped;
{
    local $ENV{ROLE_TEST_ASYNC} = 1;
    $stopped = state('stopped',0,'running');
}
my $deadline = time + 10;
sleep .02 while !-f "$tmp/stopped-0-codex.mode" && time < $deadline;
ok(-f "$tmp/stopped-0-codex.mode",'outgoing executor actually started');
one(qw(pause));
cmd($cli,qw(stop --run-id),$stopped);
is(one(qw(run show),$stopped)->{state},'stopped','live outgoing run stops cleanly');
put('roles/worker.md',"New live instructions\n");
my $handoff = one(qw(action reassign),$stopped,qw(--expected-launch),$stopped,qw(--provider copilot));
state('stopped',0,'launch_requested');
is_deeply(one(qw(action reassign),$stopped,qw(--expected-launch),$stopped,qw(--provider copilot)),
    $handoff,'reassignment request is replayable after the claim transfers');
one(qw(resume));
state('stopped',0,'applied');
is(prefix('stopped',0,'copilot'),$expected,'stopped run reassigns with the original prompt bytes');

unlink 'roles/worker.md' or die $!;
start_work('missing',work(qw(--tag backend)));
my $missing = state('missing',0,'preparation_blocked');
like(one(qw(action show),$missing)->{blocker},qr/Cannot pin role roles\/worker\.md/,'missing mapped role stops preparation');
ok(!-e "$tmp/missing-0-codex.prompt",'no provider launch on a missing role');
put('roles/worker.md',$worker);
state('missing',0,'applied');
is(prefix('missing',0,'codex'),$expected,'repairing a missing role allows preparation to continue');

start_work('common',work(qw(--tag unmapped)));
state('common',0,'applied');
is(prefix('common',0,'codex'),"[Role: roles/common.md]\n$common\n\n",'unmapped tags use common instructions only');

one(qw(workflow definition publish --id local-flow --expected 0 --file def.json));
put('local', <<'LOCAL');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
local $/;
my $request = decode_json(<STDIN>);
open my $out, '>:raw', "$ENV{ROLE_TEST}/local.request" or die $!;
print {$out} encode_json($request);
close $out or die $!;
print '{"outcome":"done","refs":{}}',"\n";
LOCAL
chmod 0700, 'local' or die $!;
my $policy = decode_json(get('policy.json'));
$policy->{definition} = 'local-flow';
$policy->{states}{worker}{executor} = "$tmp/local";
delete $policy->{states}{worker}{provider};
put('local-policy.json',encode_json($policy));
$policy_path = 'local-policy.json';
my $local_work = work(qw(--tag backend));
one(qw(workflow instance start --id local-run --definition local-flow --revision 1 --ref),"work=$local_work->{ref}");
my $local = state('local-run',0,'applied');
my $request = decode_json(get('local.request'));
is($request->{role_binding}{digest},$binding->{digest},'local adapter gets the same bundle digest');
require MIME::Base64;
is_deeply([map { MIME::Base64::decode_base64($_->{base64}) } @{$request->{roles}}],
    [$common,$worker],'local adapter receives exact role bytes in the same order');
is(one(qw(action show),$local)->{data}{result}{role_bundle_digest},$binding->{digest},'local result records the role digest');

$policy_path = 'policy.json';
start_work('corrupt',work(qw(--tag backend)));
my $corrupt = state('corrupt',0,'prepared');
StateDB::transaction("$tmp/state/servitor/servitor.sqlite3",
    "UPDATE actions SET data=json_remove(data,'\$.role_binding.files[0].base64') WHERE id='$corrupt';");
until_step(sub { ($_[0]{action} // '') eq $corrupt && ($_[0]{event} // '') eq 'blocked' });
like(one(qw(action show),$corrupt)->{blocker},qr/Pinned role.*missing or corrupt/,'damaged pin blocks dispatch even with source present');
ok(!-e "$tmp/corrupt-0-codex.prompt",'corrupt bundle cannot launch with live fallback');

done_testing();
